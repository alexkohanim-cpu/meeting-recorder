// Keeps a recording going with the screen off or another app in front: Android only lets an app use
// the microphone in the background from a foreground service, which shows a notification meanwhile.
// The recording itself stays in Flutter (lib/record/recorder.dart); this service only keeps the app
// allowed to listen, and tapping the notification brings the app back.
package com.alexkohanim.meeting_recorder

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

class RecordingService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, "Recording", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Shown while Meeting Recorder is recording"
            })
        val open = PendingIntent.getActivity(
            this, 0, packageManager.getLaunchIntentForPackage(packageName),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val text = intent?.getStringExtra("text") ?: "Recording"
        val note = Notification.Builder(this, CHANNEL)
            .setContentTitle("Meeting Recorder")
            .setContentText(text)
            .setSmallIcon(R.drawable.ic_recording)
            .setContentIntent(open)
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(ID, note, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
        } else {
            startForeground(ID, note)
        }
        return START_NOT_STICKY
    }

    companion object {
        const val CHANNEL = "recording"
        const val ID = 1
    }
}
