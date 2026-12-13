package com.partysync.party_sync

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/**
 * Minimal foreground service used while a party session is active.
 *
 * just_audio already plays audio natively; this service exists so Android does
 * not freeze the Flutter isolate (and therefore the clock-sync and drift
 * correction timers) when the app is backgrounded or the screen is off.
 */
class PlaybackService : Service() {
    companion object {
        private const val CHANNEL_ID = "party_sync_playback"
        private const val NOTIFICATION_ID = 4545
    }

    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Party Sync session",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Keeps Party Sync playing and in sync in the background."
                setShowBadge(false)
            }
            getSystemService(NotificationManager::class.java)
                .createNotificationChannel(channel)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        return START_NOT_STICKY
    }

    private fun buildNotification(): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        builder
            .setContentTitle("Party Sync")
            .setContentText("Keeping playback and sync alive in the background.")
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setOngoing(true)

        packageManager.getLaunchIntentForPackage(packageName)?.let { launchIntent ->
            val pendingIntent = PendingIntent.getActivity(
                this,
                0,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            builder.setContentIntent(pendingIntent)
        }
        return builder.build()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
