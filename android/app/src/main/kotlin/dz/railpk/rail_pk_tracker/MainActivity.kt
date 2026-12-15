package dz.railpk.rail_pk_tracker

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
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
                // v1.4.0 TTFF acceleration: request GNSS TIME assistance
                // (AGPS) right before a location request. Vendor-specific
                // extra commands — every step guarded, failures only logged.
                "agpsAssist" -> {
                    val lines = mutableListOf<String>()
                    try {
                        val lm = getSystemService(Context.LOCATION_SERVICE) as android.location.LocationManager
                        try {
                            val okTime = lm.sendExtraCommand(
                                android.location.LocationManager.GPS_PROVIDER,
                                "force_time_injection", null)
                            lines.add("force_time_injection=$okTime")
                        } catch (t: Throwable) {
                            lines.add("force_time_injection=err")
                        }
                        try {
                            val okNtp = lm.sendExtraCommand(
                                android.location.LocationManager.GPS_PROVIDER,
                                "force_ntp_injection", null)
                            lines.add("force_ntp_injection=$okNtp")
                        } catch (t: Throwable) {
                            lines.add("force_ntp_injection=err")
                        }
                    } catch (t: Throwable) {
                        Diagnostics.append(this, "agps", "assist failed: $t")
                    }
                    Diagnostics.append(this, "agps", "requested: ${lines.joinToString(", ")}")
                    result.success(true)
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
                            call.argument<String>("body") ?: ""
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
