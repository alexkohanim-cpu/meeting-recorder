// Keeps the app running with the screen off or another app in front (lib/record/stay_running.dart):
// Android lets an app use the microphone in the background, keep its network, and keep computing only
// from a foreground service, which shows a notification meanwhile. The work itself stays in Flutter;
// this service holds the app in the foreground state and a partial wake lock so the processor does
// not sleep. Recording uses the "microphone" type; model downloads and transcription "dataSync".
package com.alexkohanim.meeting_recorder

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

class WorkService : Service() {
    private var wake: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) { // the notification's Stop button
            onStop?.invoke()
            return START_NOT_STICKY
        }
        val manager = getSystemService(NotificationManager::class.java)
        // Default importance (low ones are "silent" and hidden on the lock screen), without sound or
        // vibration: the lock screen shows that a recording is going and offers Stop.
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, "Recording and transcribing", NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = "Shown while Meeting Recorder records, downloads its models or writes a transcript"
                setSound(null, null)
                enableVibration(false)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            })
        manager.deleteNotificationChannel("work") // 0.1.2-0.1.3's silent channel
        val open = PendingIntent.getActivity(
            this, 0, packageManager.getLaunchIntentForPackage(packageName),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val note = Notification.Builder(this, CHANNEL)
            .setContentTitle("Meeting Recorder")
            .setContentText(intent?.getStringExtra("text") ?: "Working")
            .setSmallIcon(R.drawable.ic_recording)
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .apply {
                if (intent?.getBooleanExtra("mic", false) == true) {
                    val stop = PendingIntent.getService(
                        this@WorkService, 1, Intent(this@WorkService, WorkService::class.java).setAction(ACTION_STOP),
                        PendingIntent.FLAG_IMMUTABLE)
                    addAction(Notification.Action.Builder(
                        Icon.createWithResource(this@WorkService, R.drawable.ic_recording), "Stop and transcribe", stop).build())
                }
            }
            .build()
        if (Build.VERSION.SDK_INT >= 29) {
            var type = 0
            if (intent?.getBooleanExtra("mic", false) == true) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            if (intent?.getBooleanExtra("work", false) == true || type == 0) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            startForeground(ID, note, type)
        } else {
            startForeground(ID, note)
        }
        if (wake == null) {
            wake = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "MeetingRecorder:work")
                .apply { setReferenceCounted(false); acquire() }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        wake?.let { if (it.isHeld) it.release() }
        wake = null
        super.onDestroy()
    }

    companion object {
        const val CHANNEL = "work-visible"
        const val ID = 1
        const val ACTION_STOP = "com.alexkohanim.meeting_recorder.STOP"
        /** Set by MainActivity: tells the app (lib/record/stay_running.dart) to stop recording. */
        var onStop: (() -> Unit)? = null
    }
}
