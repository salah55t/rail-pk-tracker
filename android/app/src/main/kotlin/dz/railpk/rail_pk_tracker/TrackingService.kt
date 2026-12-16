package dz.railpk.rail_pk_tracker

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.location.LocationManager
import android.location.GnssStatus
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log

/// Minimal, fully guarded location foreground service.
///
/// WHY OUR OWN SERVICE (crash fix): the previous attempts used
/// flutter_background_service (native crash loop) and then geolocator's
/// built-in foregroundNotificationConfig (its Java notification/startForeground
/// path runs unguarded on the main thread — any exception there kills the
/// whole process, which looked like "the app closes when I press start").
/// This service wraps EVERY step in try/catch and writes any failure to the
/// diagnostics log instead of crashing, so starting tracking can no longer
/// close the app. The location stream itself stays in the main isolate; the
/// service only keeps the process alive (and location flowing) with the
/// screen off.
class TrackingService : Service() {
    companion object {
        const val CHANNEL_ID = "railpk_tracking"
        const val NOTIFICATION_ID = 4242
        private const val WAKELOCK_TAG = "RailPkTracker:TrackingService"

        @Volatile
        var isRunning = false
            private set

        // v1.4.1: last satellite counts, mirrored at class level so the
        // method channel can read them from anywhere in the process
        // (getGnssStatus). -1 = no GNSS status received yet.
        @Volatile
        var lastSatsUsed = -1
            private set
        @Volatile
        var lastSatsInView = -1
            private set

        // v1.4.2: average C/N0 (dB-Hz) over the satellites USED in the last
        // fix — the real "signal strength" gauge for the status panel
        // (accuracy alone conflates geometry with RF quality). -1 = unknown.
        @Volatile
        var lastAvgCn0 = -1.0
            private set
    }

    private var wakeLock: PowerManager.WakeLock? = null

    // v1.4.0: GNSS satellite diagnostics — turns "الاتصال بالـ GPS بطيء"
    // complaints into hard data (how many satellites the receiver actually
    // sees/uses). Logged every 30 s while the service lives.
    private val gnssHandler = Handler(Looper.getMainLooper())
    private var gnssCallback: GnssStatus.Callback? = null
    private var gnssLogRunnable: Runnable? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            startInForeground()
            obtainWakeLock()
            registerGnssDiagnostics()
            isRunning = true
            Diagnostics.append(this, "fgs", "tracking service started")
        } catch (t: Throwable) {
            Diagnostics.append(this, "fgs", "start failed: ${Log.getStackTraceString(t)}")
            try {
                stopSelf()
            } catch (_: Throwable) {
            }
        }
        // Never auto-restart: a respawned service that fails again would
        // produce the "app also closes on re-open" crash loop.
        return START_NOT_STICKY
    }

    /// Registers a GnssStatus listener (API 24+) and a 30 s logger. Fully
    /// guarded: a missing/unreachable GNSS stack only means no diagnostics.
    private fun registerGnssDiagnostics() {
        try {
            if (Build.VERSION.SDK_INT < 24) return
            val lm = getSystemService(Context.LOCATION_SERVICE) as? LocationManager ?: return
            val fineGranted = androidx.core.content.ContextCompat.checkSelfPermission(
                this, android.Manifest.permission.ACCESS_FINE_LOCATION
            ) == android.content.pm.PackageManager.PERMISSION_GRANTED
            if (!fineGranted) return
            val cb = object : GnssStatus.Callback() {
                override fun onSatelliteStatusChanged(status: GnssStatus) {
                    try {
                        var used = 0
                        var inView = 0
                        var cn0Sum = 0.0
                        // Per-index GnssStatus API (available since API 24 —
                        // GnssStatus.getSatellite/GnssSatellite needs API 30).
                        for (i in 0 until status.satelliteCount) {
                            if (status.getCn0DbHz(i) > 0) inView++
                            if (status.usedInFix(i)) {
                                used++
                                cn0Sum += status.getCn0DbHz(i)
                            }
                        }
                        lastSatsUsed = used
                        lastSatsInView = inView
                        lastAvgCn0 = if (used > 0) cn0Sum / used else -1.0
                    } catch (_: Throwable) {
                    }
                }

                override fun onFirstFix(ttffMillis: Int) {
                    try {
                        Diagnostics.append(this@TrackingService, "gnss",
                            "first fix in ${ttffMillis}ms (sats_used=$lastSatsUsed)")
                    } catch (_: Throwable) {
                    }
                }
            }
            gnssCallback = cb
            val h = gnssHandler
            @Suppress("DEPRECATION")
            lm.registerGnssStatusCallback(cb, h)
            val logRun = object : Runnable {
                override fun run() {
                    try {
                        if (lastSatsInView >= 0) {
                            Diagnostics.append(this@TrackingService, "gnss",
                                "sats: used=$lastSatsUsed in_view=$lastSatsInView " +
                                        "avg_cn0=" +
                                        (if (lastAvgCn0 > 0) "%.1f".format(lastAvgCn0) else "-") +
                                        "dB-Hz")
                        }
                    } catch (_: Throwable) {
                    }
                    gnssHandler.postDelayed(this, 30000L)
                }
            }
            gnssLogRunnable = logRun
            gnssHandler.postDelayed(logRun, 30000L)
        } catch (t: Throwable) {
            try {
                Diagnostics.append(this, "gnss", "register failed: $t")
            } catch (_: Throwable) {
            }
        }
    }

    private fun unregisterGnssDiagnostics() {
        try {
            gnssLogRunnable?.let { gnssHandler.removeCallbacks(it) }
            gnssLogRunnable = null
            gnssCallback?.let { cb ->
                val lm = getSystemService(Context.LOCATION_SERVICE) as? LocationManager
                @Suppress("DEPRECATION")
                lm?.unregisterGnssStatusCallback(cb)
            }
            gnssCallback = null
        } catch (_: Throwable) {
        }
        lastSatsUsed = -1
        lastSatsInView = -1
        lastAvgCn0 = -1.0
    }

    private fun startInForeground() {
        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(
                NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
        } else {
            @Suppress("DEPRECATION")
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun buildNotification(): Notification {
        val iconId = applicationInfo.icon
        val pi = try {
            val launch = packageManager.getLaunchIntentForPackage(packageName)
            if (launch != null) {
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                        (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0)
                PendingIntent.getActivity(this, 0, launch, flags)
            } else {
                null
            }
        } catch (_: Throwable) {
            null
        }

        val builder =
            if (Build.VERSION.SDK_INT >= 26) {
                createChannel()
                Notification.Builder(this, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(this)
            }
        builder.setContentTitle("Rail PK Tracker")
            .setContentText("Tracking train position…")
            .setSmallIcon(if (iconId != 0) iconId else android.R.drawable.ic_menu_mylocation)
            .setOngoing(true)
        if (pi != null) {
            builder.setContentIntent(pi)
        }
        return builder.build()
    }

    private fun createChannel() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val channel = NotificationChannel(
            CHANNEL_ID, "Rail PK Tracker", NotificationManager.IMPORTANCE_LOW)
        try {
            nm.createNotificationChannel(channel)
        } catch (_: Throwable) {
        }
    }

    private fun obtainWakeLock() {
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            releaseWakeLock()
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, WAKELOCK_TAG)
            wakeLock?.setReferenceCounted(false)
            wakeLock?.acquire(12 * 60 * 60 * 1000L) // max 12 h (README targets 8 h tracking)
        } catch (_: Throwable) {
        }
    }

    private fun releaseWakeLock() {
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Throwable) {
        }
        wakeLock = null
    }

    override fun onDestroy() {
        unregisterGnssDiagnostics()
        releaseWakeLock()
        isRunning = false
        try {
            Diagnostics.append(this, "fgs", "tracking service stopped")
        } catch (_: Throwable) {
        }
        super.onDestroy()
    }
}
