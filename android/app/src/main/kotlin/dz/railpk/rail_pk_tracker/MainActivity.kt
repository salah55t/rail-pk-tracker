package dz.railpk.rail_pk_tracker

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pendingNotifResult: MethodChannel.Result? = null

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
    }
}
