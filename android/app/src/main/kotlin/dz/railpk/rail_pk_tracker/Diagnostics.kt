package dz.railpk.rail_pk_tracker

import android.content.Context
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/// Tiny diagnostics log persisted to the app's external files directory so a
/// device-side crash or plugin failure can be read back inside the app
/// (Settings -> Error log) without adb. Every operation is guarded: logging
/// must never itself crash the app.
object Diagnostics {
    const val MAX_BYTES = 262144 // keep the log bounded (256 KiB)

    private fun file(ctx: Context): File {
        val dir = ctx.getExternalFilesDir(null)
        // Fallback to internal storage if the external dir is unavailable.
        return File(dir ?: ctx.filesDir, "crash_log.txt")
    }

    @Synchronized
    fun append(ctx: Context, tag: String, message: String) {
        try {
            val f = file(ctx)
            val ts = SimpleDateFormat("MM-dd HH:mm:ss", Locale.US).format(Date())
            val line = "$ts [$tag] $message\n"
            if (f.exists() && f.length() > MAX_BYTES) {
                f.writeText(line) // start a fresh log when it grows too large
            } else {
                f.appendText(line)
            }
        } catch (_: Throwable) {
        }
    }

    @Synchronized
    fun read(ctx: Context): String {
        return try {
            val f = file(ctx)
            if (f.exists()) f.readText() else ""
        } catch (_: Throwable) {
            ""
        }
    }

    @Synchronized
    fun clear(ctx: Context) {
        try {
            file(ctx).delete()
        } catch (_: Throwable) {
        }
    }
}
