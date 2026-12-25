package dz.railpk.rail_pk_tracker

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.telephony.SmsManager
import android.telephony.TelephonyManager
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat

/**
 * Native support for the arrival alarm (v1.3.0, extended v1.4.6). Everything
 * here is defensive: a missing ringtone, a revoked permission or a device
 * without a vibrator must degrade ONE alarm capability, never crash the app.
 *
 * Capabilities:
 *  - startRinger / stopRinger : loop the chosen alarm sound on the alarm
 *    stream at the chosen volume, vibrate, wake the screen and post a
 *    full-screen-intent notification so the alarm is visible even when the
 *    app is backgrounded.
 *  - testSound : 2.5 s ringtone preview (no vibration/notification) so the
 *    user can audition a sound before arming.
 *  - listRingtones : the device's alarm ringtones (title + content URI).
 *  - requestSmsPermission / hasSmsPermission : SEND_SMS runtime flow.
 *  - sendSms : direct send via SmsManager (multipart-aware, sent-status
 *    logged to Diagnostics).
 *  - openSmsComposer : fallback that opens the default SMS app with the
 *    number and body prefilled (no permission required).
 */
object AlarmSupport {
    private const val CHANNEL_ID = "railpk_alarm"
    private const val NOTIF_ID = 2001
    // App-private action (the system's android.provider.Telephony.SMS_SENT is
    // a protected broadcast and must not be reused for our own PendingIntents).
    private const val ACTION_SMS_SENT = "dz.railpk.rail_pk_tracker.SMS_SENT"

    private var player: MediaPlayer? = null
    private var vibrator: Vibrator? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var savedAlarmVolume = -1
    private var sentReceiverRegistered = false

    // Ringtone preview (testSound) — separate from the alarm ringer so a
    // preview can never cancel a firing alarm.
    private var previewPlayer: MediaPlayer? = null
    private var previewSavedVolume = -1
    private val handler = Handler(Looper.getMainLooper())

    // ------------------------------------------------------------------ //
    //  Ringer                                                            //
    // ------------------------------------------------------------------ //

    /**
     * Starts the looping alarm sound + vibration + wake + notification.
     * v1.4.6: [soundUri] selects the per-alarm ringtone (empty/null = device
     * default alarm sound) and [volumePct] (10..100) the alarm-stream volume
     * while ringing (the previous volume is restored by stopRinger).
     */
    fun startRinger(
        activity: Activity,
        title: String,
        body: String,
        soundUri: String? = null,
        volumePct: Int = 100
    ): Boolean {
        var ok = false
        try {
            wakeScreen(activity)
            bringToFront(activity)
            postAlarmNotification(activity, title.ifEmpty { "Rail PK Tracker" }, body)
            ok = try { startSound(activity, soundUri, volumePct) } catch (t: Throwable) {
                Diagnostics.append(activity, "alarm", "sound failed: $t")
                false
            }
            startVibration(activity)
        } catch (t: Throwable) {
            Diagnostics.append(activity, "alarm", "startRinger failed: $t")
        }
        return ok
    }

    /** Stops every ringer component. Safe to call multiple times. */
    fun stopRinger(activity: Activity): Boolean {
        var ok = true
        try {
            cancelAlarmNotification(activity)
        } catch (t: Throwable) {
            ok = false
        }
        try {
            player?.let { p ->
                try {
                    if (p.isPlaying) p.stop()
                } catch (_: Throwable) {
                }
                p.release()
            }
        } catch (t: Throwable) {
            ok = false
        }
        player = null
        try {
            vibrator?.cancel()
        } catch (_: Throwable) {
        }
        vibrator = null
        try {
            wakeLock?.let { if (it.isHeld) it.release() }
        } catch (_: Throwable) {
        }
        wakeLock = null
        // Restore the alarm volume we changed when the ringer started.
        try {
            if (savedAlarmVolume >= 0) {
                val am = activity.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                am?.setStreamVolume(AudioManager.STREAM_ALARM, savedAlarmVolume, 0)
                savedAlarmVolume = -1
            }
        } catch (_: Throwable) {
        }
        return ok
    }

    private fun startSound(activity: Activity, soundUri: String? = null, volumePct: Int = 100): Boolean {
        if (player?.isPlaying == true) return true // already ringing
        val uri = resolveSoundUri(activity, soundUri) ?: return false
        val mp = MediaPlayer()
        mp.setDataSource(activity, uri)
        mp.setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ALARM)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
        )
        mp.setLooping(true)
        mp.prepare()
        mp.start()
        player = mp
        // v1.4.6: honor the per-alarm volume (10..100 % of the alarm stream
        // maximum). The pre-ring volume is restored by stopRinger.
        try {
            val am = activity.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            if (am != null && savedAlarmVolume < 0) {
                savedAlarmVolume = am.getStreamVolume(AudioManager.STREAM_ALARM)
                val max = am.getStreamMaxVolume(AudioManager.STREAM_ALARM)
                val pct = volumePct.coerceIn(10, 100)
                val target = (max * pct + 99) / 100 // ceil, min 1
                am.setStreamVolume(AudioManager.STREAM_ALARM,
                    target.coerceIn(1, max), 0)
                Diagnostics.append(activity, "alarm",
                    "alarm volume $pct% ($target/$max)")
            }
        } catch (_: Throwable) {
        }
        return true
    }

    /** Custom URI first (guarded), then the device default alarm sound. */
    private fun resolveSoundUri(ctx: Context, custom: String?): Uri? {
        if (!custom.isNullOrEmpty()) {
            try {
                val u = Uri.parse(custom)
                ctx.contentResolver.openInputStream(u)?.close()
                return u
            } catch (t: Throwable) {
                Diagnostics.append(ctx, "alarm",
                    "custom ringtone unavailable, using default: $t")
            }
        }
        for (type in intArrayOf(
            RingtoneManager.TYPE_ALARM,
            RingtoneManager.TYPE_RINGTONE,
            RingtoneManager.TYPE_NOTIFICATION
        )) {
            try {
                val uri = RingtoneManager.getDefaultUri(type)
                if (uri != null) return uri
            } catch (_: Throwable) {
            }
        }
        return null
    }

    // ------------------------------------------------------------------ //
    //  Ringtone preview (v1.4.6)                                          //
    // ------------------------------------------------------------------ //

    /**
     * Plays the chosen ringtone for ~2.5 s at the chosen volume (alarm
     * stream, no vibration, no notification). Any running preview is stopped
     * first. Fully guarded.
     */
    fun testSound(activity: Activity, soundUri: String, volumePct: Int): Boolean {
        return try {
            stopPreview()
            val am = activity.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                ?: return false
            val max = am.getStreamMaxVolume(AudioManager.STREAM_ALARM)
            val pct = volumePct.coerceIn(10, 100)
            val target = ((max * pct + 99) / 100).coerceIn(1, max)
            previewSavedVolume = am.getStreamVolume(AudioManager.STREAM_ALARM)
            am.setStreamVolume(AudioManager.STREAM_ALARM, target, 0)
            val uri = resolveSoundUri(activity, soundUri) ?: return false
            val mp = MediaPlayer()
            mp.setDataSource(activity, uri)
            mp.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ALARM)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
            )
            mp.setLooping(false)
            mp.prepare()
            mp.start()
            previewPlayer = mp
            // One-shot: hard-stop after 2.5 s and restore the user's volume.
            handler.postDelayed({
                stopPreview()
                try {
                    if (previewSavedVolume >= 0) {
                        am.setStreamVolume(AudioManager.STREAM_ALARM, previewSavedVolume, 0)
                    }
                    previewSavedVolume = -1
                } catch (_: Throwable) {}
            }, 2500L)
            true
        } catch (t: Throwable) {
            Diagnostics.append(activity, "alarm", "testSound failed: $t")
            false
        }
    }

    private fun stopPreview() {
        try {
            previewPlayer?.let { p ->
                try {
                    if (p.isPlaying) p.stop()
                } catch (_: Throwable) {}
                p.release()
            }
        } catch (_: Throwable) {}
        previewPlayer = null
    }

    /**
     * v1.4.6: the device's alarm ringtones (RingtoneManager, TYPE_ALARM).
     * Returns [{title, uri}]; a failure degrades to an empty list and the
     * UI falls back to the single "system default" option.
     */
    fun listRingtones(ctx: Context): List<Map<String, String>> {
        val out = mutableListOf<Map<String, String>>()
        try {
            val rm = RingtoneManager(ctx)
            rm.setType(RingtoneManager.TYPE_ALARM)
            val cursor = rm.cursor
            while (cursor.moveToNext() && out.size < 40) {
                try {
                    val title = cursor.getString(RingtoneManager.TITLE_COLUMN_INDEX) ?: continue
                    val uri = rm.getRingtoneUri(cursor.position).toString()
                    if (uri.isNotEmpty()) out.add(mapOf("title" to title, "uri" to uri))
                } catch (_: Throwable) {
                }
            }
            cursor.close()
        } catch (t: Throwable) {
            Diagnostics.append(ctx, "alarm", "listRingtones failed: $t")
        }
        return out
    }

    private fun startVibration(ctx: Context) {
        try {
            val v = if (Build.VERSION.SDK_INT >= 31)
                ctx.getSystemService(Vibrator::class.java)
            else
                @Suppress("DEPRECATION")
                ctx.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            v ?: return
            val pattern = longArrayOf(0, 900, 400, 900, 400)
            if (Build.VERSION.SDK_INT >= 26) {
                v.vibrate(VibrationEffect.createWaveform(pattern, 0))
            } else {
                @Suppress("DEPRECATION")
                v.vibrate(pattern, 0)
            }
            vibrator = v
        } catch (t: Throwable) {
            Diagnostics.append(ctx, "alarm", "vibration failed: $t")
        }
    }

    private fun wakeScreen(activity: Activity) {
        try {
            val pm = activity.getSystemService(Context.POWER_SERVICE) as PowerManager
            @Suppress("DEPRECATION")
            val wl = pm.newWakeLock(
                PowerManager.SCREEN_BRIGHT_WAKE_LOCK
                        or PowerManager.ACQUIRE_CAUSES_WAKEUP
                        or PowerManager.ON_AFTER_RELEASE,
                "railpk:alarm"
            )
            wl.acquire(120_000L)
            wakeLock = wl
        } catch (t: Throwable) {
            Diagnostics.append(activity, "alarm", "wake failed: $t")
        }
    }

    /** Best-effort: shows the app when it is in the foreground task. */
    private fun bringToFront(activity: Activity) {
        try {
            val i = Intent(activity, activity.javaClass)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
                        or Intent.FLAG_ACTIVITY_SINGLE_TOP
                        or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            activity.startActivity(i)
        } catch (t: Throwable) {
            Diagnostics.append(activity, "alarm", "bringToFront failed: $t")
        }
    }

    private fun alarmChannel(ctx: Context): NotificationChannel? {
        if (Build.VERSION.SDK_INT < 26) return null
        val ch = NotificationChannel(
            CHANNEL_ID, "Rail PK Alarm", NotificationManager.IMPORTANCE_HIGH
        )
        ch.setDescription("Arrival alarm")
        ch.enableVibration(false)
        ch.setSound(null, null)
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.createNotificationChannel(ch)
        return ch
    }

    private fun postAlarmNotification(ctx: Context, title: String, body: String) {
        try {
            alarmChannel(ctx)
            val tap = PendingIntent.getActivity(
                ctx, 98,
                Intent(ctx, ctx.javaClass)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
                            or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            val full = PendingIntent.getActivity(
                ctx, 99,
                Intent(ctx, ctx.javaClass)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
                            or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            val b = NotificationCompat.Builder(ctx, CHANNEL_ID)
                .setSmallIcon(android.R.drawable.ic_lock_idle_alarm)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setPriority(NotificationCompat.PRIORITY_MAX)
                .setCategory(NotificationCompat.CATEGORY_ALARM)
                .setAutoCancel(true)
                .setContentIntent(tap)
                .setFullScreenIntent(full, true)
            val n: Notification = b.build()
            if (Build.VERSION.SDK_INT < 33 ||
                ContextCompat.checkSelfPermission(
                    ctx, Manifest.permission.POST_NOTIFICATIONS
                ) == PackageManager.PERMISSION_GRANTED
            ) {
                NotificationManagerCompat.from(ctx).notify(NOTIF_ID, n)
            }
        } catch (t: Throwable) {
            Diagnostics.append(ctx, "alarm", "notification failed: $t")
        }
    }

    private fun cancelAlarmNotification(ctx: Context) {
        try {
            NotificationManagerCompat.from(ctx).cancel(NOTIF_ID)
        } catch (_: Throwable) {
        }
    }

    // ------------------------------------------------------------------ //
    //  SMS                                                               //
    // ------------------------------------------------------------------ //

    fun hasSmsPermission(ctx: Context): Boolean =
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.SEND_SMS) ==
                PackageManager.PERMISSION_GRANTED

    /** Returns true when granted (either already or after the OS dialog). */
    fun requestSmsPermission(activity: Activity, onAnswered: (Boolean) -> Unit): Boolean {
        if (hasSmsPermission(activity)) return true
        try {
            ActivityCompat.requestPermissions(
                activity, arrayOf(Manifest.permission.SEND_SMS), 4212
            )
        } catch (t: Throwable) {
            Diagnostics.append(activity, "sms", "request failed: $t")
            onAnswered(false)
            return false
        }
        // Answer arrives in MainActivity.onRequestPermissionsResult.
        return false
    }

    private fun smsManager(ctx: Context): SmsManager? = try {
        if (Build.VERSION.SDK_INT >= 31)
            ctx.getSystemService(SmsManager::class.java)
        else
            @Suppress("DEPRECATION")
            SmsManager.getDefault()
    } catch (t: Throwable) {
        Diagnostics.append(ctx, "sms", "smsManager unavailable: $t")
        null
    }

    /**
     * Sends [message] to [phone]. Returns a map consumed by Dart:
     * {ok: true, parts: n} on success or {ok: false, error: reason}.
     */
    fun sendSms(activity: Activity, phone: String, message: String): Map<String, Any> {
        if (phone.isEmpty()) return mapOf("ok" to false, "error" to "empty_number")
        if (!hasSmsPermission(activity)) return mapOf("ok" to false, "error" to "no_permission")
        val sm = smsManager(activity)
            ?: return mapOf("ok" to false, "error" to "sms_manager_unavailable")
        // No SIM -> the enqueue would fail anyway with a confusing error.
        try {
            val tm = activity.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
            if (tm != null && tm.simState == TelephonyManager.SIM_STATE_ABSENT) {
                return mapOf("ok" to false, "error" to "no_sim")
            }
        } catch (_: Throwable) {
        }
        return try {
            val parts = sm.divideMessage(message)
            registerSentReceiver(activity)
            val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            // SmsManager's Java API expects ArrayList<PendingIntent>.
            val sentPis = ArrayList<PendingIntent>(parts.size)
            parts.forEachIndexed { i, _ ->
                sentPis.add(
                    PendingIntent.getBroadcast(
                        activity, 3000 + i,
                        Intent(ACTION_SMS_SENT).setPackage(activity.packageName),
                        flags
                    )
                )
            }
            if (parts.size == 1) {
                sm.sendTextMessage(phone, null, message, sentPis[0], null)
            } else {
                sm.sendMultipartTextMessage(phone, null, parts, sentPis, null)
            }
            Diagnostics.append(activity, "sms", "queued to $phone (${parts.size} part)")
            mapOf("ok" to true, "parts" to parts.size.toLong())
        } catch (t: Throwable) {
            Diagnostics.append(activity, "sms", "send failed: $t")
            mapOf("ok" to false, "error" to (t.message ?: "send_exception"))
        }
    }

    /** One receiver per process: logs the carrier's sent/failed result. */
    private fun registerSentReceiver(activity: Activity) {
        if (sentReceiverRegistered) return
        try {
            val receiver = object : BroadcastReceiver() {
                override fun onReceive(ctx: Context, intent: Intent) {
                    try {
                        val code = resultCode
                        val msg = if (code == android.app.Activity.RESULT_OK)
                            "SMS sent OK"
                        else "SMS send failed (resultCode=$code)"
                        Diagnostics.append(ctx, "sms", msg)
                    } catch (_: Throwable) {
                    }
                }
            }
            // Application context: the receiver outlives the Activity, so
            // registering on the Activity leaked it (and stopped receiving
            // after the Activity was recreated while the flag stayed true).
            val appCtx = activity.applicationContext
            ContextCompat.registerReceiver(
                appCtx, receiver, IntentFilter(ACTION_SMS_SENT),
                ContextCompat.RECEIVER_NOT_EXPORTED
            )
            sentReceiverRegistered = true
        } catch (t: Throwable) {
            Diagnostics.append(activity, "sms", "receiver register failed: $t")
        }
    }

    /** Opens the default SMS app with number + body prefilled. */
    fun openSmsComposer(activity: Activity, phone: String, message: String): Boolean {
        return try {
            val i = Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:$phone"))
            i.putExtra("sms_body", message)
            activity.startActivity(i)
            true
        } catch (t: Throwable) {
            Diagnostics.append(activity, "sms", "composer failed: $t")
            false
        }
    }
}
