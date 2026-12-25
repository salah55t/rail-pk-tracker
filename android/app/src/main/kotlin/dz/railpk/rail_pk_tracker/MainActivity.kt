package dz.railpk.rail_pk_tracker

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pendingNotifResult: MethodChannel.Result? = null
    private var pendingSmsResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        installCrashLogger()
    }

    /// Persist the stack trace of any uncaught Java/native exception to a
    /// shareable file (readable in-app: Settings -> Error log) so a
    /// device-side crash can be diagnosed without adb. The default handler is
    /// still invoked so the OS behaves normally.
    private fun installCrashLogger() {
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, throwable ->
            try {
                Diagnostics.append(
                    this,
                    "crash",
                    "thread=${thread.name}: ${Log.getStackTraceString(throwable)}")
            } catch (_: Throwable) {
            }
            previous?.uncaughtException(thread, throwable)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // POST_NOTIFICATIONS request (Android 13+) so the tracking
        // notification is visible.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dz.railpk.rail_pk_tracker/permissions"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "requestNotifications" -> {
                    if (Build.VERSION.SDK_INT < 33) {
                        result.success(true) // not needed below Android 13
                    } else if (ContextCompat.checkSelfPermission(
                            this, Manifest.permission.POST_NOTIFICATIONS
                        ) == PackageManager.PERMISSION_GRANTED
                    ) {
                        result.success(true)
                    } else {
                        // Ask the OS; the answer arrives in onRequestPermissionsResult.
                        pendingNotifResult = result
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                            4211
                        )
                    }
                }
                // v1.3.7: battery-optimization whitelist so the location
                // foreground service survives OEM battery savers with the
                // screen off. Idempotent: a no-op when already exempt. Every
                // failure degrades to success(false) — never a crash.
                "requestIgnoreBatteryOptimizations" -> {
                    val ok = try {
                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
                            true
                        } else {
                            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                            if (pm.isIgnoringBatteryOptimizations(packageName)) {
                                true // already whitelisted
                            } else {
                                startActivity(
                                    Intent(
                                        Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                        Uri.parse("package:$packageName")
                                    )
                                )
                                true // dialog shown; user decides there
                            }
                        }
                    } catch (t: Throwable) {
                        Diagnostics.append(
                            this, "perm",
                            "battery exemption request failed: $t")
                        false
                    }
                    result.success(ok)
                }
                else -> result.notImplemented()
            }
        }

        // Tracking foreground service + diagnostics log controls. Every
        // method is guarded and always answers success(): a native failure
        // must degrade to a false/empty result, never crash the process.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dz.railpk.rail_pk_tracker/tracking_service"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "startTrackingService" -> {
                    val ok = try {
                        ContextCompat.startForegroundService(
                            this, Intent(this, TrackingService::class.java))
                        true
                    } catch (t: Throwable) {
                        Diagnostics.append(this, "fgs", "startTrackingService failed: $t")
                        false
                    }
                    result.success(ok)
                }
                "stopTrackingService" -> {
                    val ok = try {
                        stopService(Intent(this, TrackingService::class.java))
                        true
                    } catch (t: Throwable) {
                        Diagnostics.append(this, "fgs", "stopTrackingService failed: $t")
                        false
                    }
                    result.success(ok)
                }
                // v1.4.0 → v1.4.1 full AGPS/PSDS suite: before a location
                // request the app (a) clears STALE aiding data when the last
                // good fix is older than ~2 h (ephemeris lifetime — a warm
                // start with fresh aiding beats a cold start decoding
                // garbage), then (b) requests orbit (PSDS/XTRA) + time
                // (NTP) injection. Every command is vendor-specific and
                // independently guarded: failures are logged, never fatal.
                "agpsAssist" -> {
                    val lines = mutableListOf<String>()
                    try {
                        val lm = getSystemService(Context.LOCATION_SERVICE) as android.location.LocationManager
                        // (a) stale-aiding reset. Freshness proxy: the last
                        // fix timestamp persisted by the Dart side
                        // (flutter.last_accepted_fix_ms in
                        // FlutterSharedPreferences).
                        try {
                            val prefs = getSharedPreferences(
                                "FlutterSharedPreferences", Context.MODE_PRIVATE)
                            val lastFixMs = prefs.getLong("flutter.last_accepted_fix_ms", 0L)
                            val ageMin = if (lastFixMs > 0)
                                (System.currentTimeMillis() - lastFixMs) / 60000L else -1L
                            if (lastFixMs == 0L || ageMin > 120L) {
                                try {
                                    val ok = lm.sendExtraCommand(
                                        android.location.LocationManager.GPS_PROVIDER,
                                        "delete_aiding_data", null)
                                    lines.add("delete_aiding_data=$ok(stale=" +
                                            (if (ageMin < 0) "never" else "${ageMin}min") + ")")
                                } catch (t: Throwable) {
                                    lines.add("delete_aiding_data=err")
                                }
                            } else {
                                lines.add("delete_aiding_data=skip(fresh=${ageMin}min)")
                            }
                        } catch (t: Throwable) {
                            lines.add("delete_aiding_data=err")
                        }
                        // (b) orbit + time assistance — Qualcomm PSDS/XTRA
                        // and generic NTP/time. Unsupported chips answer
                        // false/err; the framework injects time by itself
                        // when network time is available.
                        for (cmd in listOf(
                                "force_psds_injection", "force_xtra_injection",
                                "force_ntp_injection", "force_time_injection")) {
                            try {
                                val ok = lm.sendExtraCommand(
                                    android.location.LocationManager.GPS_PROVIDER, cmd, null)
                                lines.add("$cmd=$ok")
                            } catch (t: Throwable) {
                                lines.add("$cmd=err")
                            }
                        }
                    } catch (t: Throwable) {
                        Diagnostics.append(this, "agps", "assist failed: $t")
                    }
                    Diagnostics.append(this, "agps", "requested: ${lines.joinToString(", ")}")
                    result.success(true)
                }
                // v1.4.1: live network-provider assist window (see NetAssist).
                // Guarded: any failure just skips the feature.
                "netAssistStart" -> {
                    val durSec = (call.argument<Int>("duration_sec") ?: 150)
                        .coerceIn(10, 600).toLong() * 1000L
                    try {
                        NetAssist.start(this, durSec)
                    } catch (t: Throwable) {
                        Diagnostics.append(this, "net", "netAssistStart failed: $t")
                    }
                    result.success(true)
                }
                "netAssistStop" -> {
                    try {
                        NetAssist.stop()
                    } catch (_: Throwable) {}
                    result.success(true)
                }
                "netAssistStatus" -> {
                    result.success(try {
                        NetAssist.status()
                    } catch (_: Throwable) {
                        null
                    })
                }
                // v1.4.1: satellite counters for the UI acquisition banner.
                // v1.4.2: + average C/N0 over used satellites (signal gauge).
                "getGnssStatus" -> {
                    result.success(mapOf(
                        "has" to TrackingService.isRunning,
                        "used" to TrackingService.lastSatsUsed,
                        "view" to TrackingService.lastSatsInView,
                        "avg_cn0" to TrackingService.lastAvgCn0))
                }
                // v1.4.2: live network status for the main-screen status
                // panel (Wi-Fi / mobile data / none + validated internet).
                // Guarded: any failure degrades to an "unknown" answer.
                "getNetworkStatus" -> {
                    result.success(try {
                        val cm = getSystemService(Context.CONNECTIVITY_SERVICE)
                                as? android.net.ConnectivityManager
                        if (cm == null) {
                            mapOf("connected" to false, "type" to "unknown",
                                  "internet" to false)
                        } else if (Build.VERSION.SDK_INT >= 23) {
                            val caps = cm.activeNetwork?.let {
                                cm.getNetworkCapabilities(it)
                            }
                            if (caps == null) {
                                mapOf("connected" to false, "type" to "none",
                                      "internet" to false)
                            } else {
                                val type = when {
                                    caps.hasTransport(android.net.NetworkCapabilities
                                        .TRANSPORT_WIFI) -> "wifi"
                                    caps.hasTransport(android.net.NetworkCapabilities
                                        .TRANSPORT_CELLULAR) -> "cellular"
                                    caps.hasTransport(android.net.NetworkCapabilities
                                        .TRANSPORT_ETHERNET) -> "ethernet"
                                    else -> "other"
                                }
                                mapOf(
                                    "connected" to true,
                                    "type" to type,
                                    "internet" to caps.hasCapability(
                                        android.net.NetworkCapabilities
                                            .NET_CAPABILITY_VALIDATED))
                            }
                        } else {
                            @Suppress("DEPRECATION")
                            val ni = cm.activeNetworkInfo
                            val t = when (ni?.type) {
                                android.net.ConnectivityManager.TYPE_WIFI -> "wifi"
                                android.net.ConnectivityManager.TYPE_MOBILE -> "cellular"
                                android.net.ConnectivityManager.TYPE_ETHERNET -> "ethernet"
                                null -> "none"
                                else -> "other"
                            }
                            mapOf("connected" to (ni != null && ni.isConnected),
                                  "type" to t,
                                  "internet" to (ni != null && ni.isConnected))
                        }
                    } catch (_: Throwable) {
                        mapOf("connected" to false, "type" to "unknown",
                              "internet" to false)
                    })
                }
                "appendLog" -> {
                    val msg = call.argument<String>("message") ?: ""
                    try {
                        Diagnostics.append(this, "dart", msg)
                    } catch (_: Throwable) {
                    }
                    result.success(true)
                }
                "readLog" -> {
                    result.success(Diagnostics.read(this))
                }
                "clearLog" -> {
                    try {
                        Diagnostics.clear(this)
                    } catch (_: Throwable) {
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // Arrival alarm (v1.3.0): ringer + SMS. Every method is guarded and
        // always answers success(): a native failure must degrade one alarm
        // capability, never crash the process.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dz.railpk.rail_pk_tracker/alarm"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "startRinger" -> {
                    val ok = try {
                        AlarmSupport.startRinger(
                            this,
                            call.argument<String>("title") ?: "",
                            call.argument<String>("body") ?: "",
                            call.argument<String>("soundUri"),
                            call.argument<Int>("volumePct") ?: 100
                        )
                    } catch (t: Throwable) {
                        Diagnostics.append(this, "alarm", "startRinger failed: $t")
                        false
                    }
                    result.success(ok)
                }
                "stopRinger" -> {
                    val ok = try {
                        AlarmSupport.stopRinger(this)
                    } catch (t: Throwable) {
                        Diagnostics.append(this, "alarm", "stopRinger failed: $t")
                        false
                    }
                    result.success(ok)
                }
                // v1.4.6: 2.5 s ringtone preview at the chosen volume.
                "testSound" -> {
                    val ok = try {
                        AlarmSupport.testSound(
                            this,
                            call.argument<String>("soundUri") ?: "",
                            call.argument<Int>("volumePct") ?: 100
                        )
                    } catch (t: Throwable) {
                        Diagnostics.append(this, "alarm", "testSound failed: $t")
                        false
                    }
                    result.success(ok)
                }
                // v1.4.6: device alarm ringtones for the per-alarm picker.
                "listRingtones" -> {
                    val ringtones = try {
                        AlarmSupport.listRingtones(this)
                    } catch (t: Throwable) {
                        Diagnostics.append(this, "alarm", "listRingtones channel failed: $t")
                        emptyList<Map<String, String>>()
                    }
                    result.success(ringtones)
                }
                "hasSmsPermission" -> {
                    result.success(AlarmSupport.hasSmsPermission(this))
                }
                "requestSmsPermission" -> {
                    if (AlarmSupport.hasSmsPermission(this)) {
                        result.success(true)
                    } else {
                        pendingSmsResult = result
                        val ok = AlarmSupport.requestSmsPermission(this) { granted ->
                            pendingSmsResult?.success(granted)
                            pendingSmsResult = null
                        }
                        if (ok) {
                            // Already granted synchronously (race).
                            pendingSmsResult = null
                            result.success(true)
                        }
                    }
                }
                "sendSms" -> {
                    val r = try {
                        AlarmSupport.sendSms(
                            this,
                            call.argument<String>("phone") ?: "",
                            call.argument<String>("message") ?: ""
                        )
                    } catch (t: Throwable) {
                        Diagnostics.append(this, "sms", "sendSms channel failed: $t")
                        mapOf("ok" to false, "error" to "channel_exception")
                    }
                    result.success(r)
                }
                "openSmsComposer" -> {
                    val ok = try {
                        AlarmSupport.openSmsComposer(
                            this,
                            call.argument<String>("phone") ?: "",
                            call.argument<String>("message") ?: ""
                        )
                    } catch (t: Throwable) {
                        Diagnostics.append(this, "sms", "openSmsComposer failed: $t")
                        false
                    }
                    result.success(ok)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 4211) {
            val granted = grantResults.isNotEmpty() &&
                    grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingNotifResult?.success(granted)
            pendingNotifResult = null
        }
        if (requestCode == 4212) {
            val granted = grantResults.isNotEmpty() &&
                    grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingSmsResult?.success(granted)
            pendingSmsResult = null
        }
    }
}

/// v1.4.1: NETWORK_PROVIDER assist window — during GNSS acquisition the
/// app opens a short live window on the network location provider:
///  1. an INSTANT approximate position (cell/Wi-Fi) shown in the UI while
///     the map would otherwise stay empty on a cold app start (the keeper
///     had no time to produce anything yet),
///  2. wakes the network-location stack, which several GNSS HALs use to
///     seed the chip with approximate position + time (faster first fix),
///  3. logs network fix quality next to the satellite counters, so
///     "slow acquisition" becomes measurable on both sides (net vs gnss).
/// Fully guarded: a missing/broken NETWORK_PROVIDER only costs the logs.
object NetAssist {
    @Volatile private var lm: android.location.LocationManager? = null
    @Volatile private var listener: android.location.LocationListener? = null
    @Volatile private var timeout: Runnable? = null
    private val handler = Handler(Looper.getMainLooper())
    @Volatile private var lastLogAtMs = 0L

    @Volatile var lat = 0.0
    @Volatile var lon = 0.0
    @Volatile var accM = 0.0
    @Volatile var lastFixAtMs = 0L
    @Volatile var fixes = 0
    @Volatile var active = false
        private set

    fun start(ctx: Context, durationMs: Long) {
        try {
            stop()
            val l = ctx.getSystemService(Context.LOCATION_SERVICE)
                    as? android.location.LocationManager ?: return
            val fine = ContextCompat.checkSelfPermission(
                ctx, Manifest.permission.ACCESS_FINE_LOCATION
            ) == PackageManager.PERMISSION_GRANTED
            if (!fine) return
            lm = l
            // Last-known first: usually instant and already useful.
            try {
                val lk = l.getLastKnownLocation(
                    android.location.LocationManager.NETWORK_PROVIDER)
                if (lk != null) {
                    record(lk)
                    Diagnostics.append(ctx, "net",
                        "last_known acc=${lk.accuracy.toInt()}m " +
                                "age=${(System.currentTimeMillis() - lk.time) / 1000}s")
                } else {
                    Diagnostics.append(ctx, "net", "last_known: none")
                }
            } catch (_: Throwable) {}
            val li = object : android.location.LocationListener {
                override fun onLocationChanged(loc: android.location.Location) {
                    try {
                        record(loc)
                        val now = System.currentTimeMillis()
                        if (now - lastLogAtMs > 15000) {
                            lastLogAtMs = now
                            Diagnostics.append(ctx, "net",
                                "fix#$fixes acc=${loc.accuracy.toInt()}m " +
                                        "lat=%.4f lon=%.4f"
                                            .format(loc.latitude, loc.longitude))
                        }
                    } catch (_: Throwable) {}
                }
                // v1.4.8 FIX: Android 10 (API 29) has NO default
                // implementations for these three callbacks — the framework
                // defaults only exist from API 30. Relying on them compiled
                // fine but crashed the MAIN thread with
                // java.lang.AbstractMethodError:onProviderDisabled the
                // moment a provider event arrived (e.g. location off at app
                // open), killing the process before any UI could show —
                // "the app doesn't open at all" on Android 10 devices
                // (Redmi 7 / MIUI 12.5.3). Explicit empty overrides are
                // required for API <= 29 compatibility.
                override fun onProviderEnabled(provider: String) {}
                override fun onProviderDisabled(provider: String) {}
                override fun onStatusChanged(
                    provider: String, status: Int, extras: android.os.Bundle?
                ) {}
            }
            listener = li
            l.requestLocationUpdates(
                android.location.LocationManager.NETWORK_PROVIDER, 1000L, 0f, li)
            active = true
            val t = Runnable { stop() }
            timeout = t
            handler.postDelayed(t, durationMs)
            Diagnostics.append(ctx, "net", "assist window started (${durationMs / 1000}s)")
        } catch (t: Throwable) {
            Diagnostics.append(ctx, "net", "start failed: $t")
        }
    }

    fun stop() {
        try {
            listener?.let { li -> lm?.removeUpdates(li) }
        } catch (_: Throwable) {}
        listener = null
        timeout?.let { handler.removeCallbacks(it) }
        timeout = null
        active = false
    }

    private fun record(loc: android.location.Location) {
        lat = loc.latitude
        lon = loc.longitude
        accM = loc.accuracy.toDouble()
        lastFixAtMs = System.currentTimeMillis()
        fixes++
    }

    fun status(): Map<String, Any?> = mapOf(
        "lat" to lat,
        "lon" to lon,
        "acc_m" to accM,
        "age_ms" to (if (lastFixAtMs > 0) System.currentTimeMillis() - lastFixAtMs else -1L),
        "fixes" to fixes,
        "active" to active,
    )
}
