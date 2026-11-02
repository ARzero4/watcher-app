package dev.abhiman.watcher

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

// Keeps the app running while films download, with their progress in a notification. The
// downloading itself stays in Dart; this only stops Android from pausing or ending the app
// once it's in the background.
class DownloadService : Service() {
    companion object {
        private const val CHANNEL = "downloads"
        private const val ID = 4107
        private var running = false

        fun show(context: Context, active: Boolean, title: String, text: String, progress: Int) {
            if (!active) {
                if (running) context.stopService(Intent(context, DownloadService::class.java))
                return
            }
            if (running) {
                // Already in the foreground: only the notification changes.
                manager(context).notify(ID, build(context, title, text, progress))
                return
            }
            val intent = Intent(context, DownloadService::class.java)
                .putExtra("title", title)
                .putExtra("text", text)
                .putExtra("progress", progress)
            try {
                if (Build.VERSION.SDK_INT >= 26) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (e: Exception) {
                // Android refuses a new foreground service from the background. The downloads
                // carry on while the app is open, and the next update tries again.
            }
        }

        private fun manager(context: Context) =
            context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        private fun build(context: Context, title: String, text: String, progress: Int): Notification {
            if (Build.VERSION.SDK_INT >= 26) {
                manager(context).createNotificationChannel(
                    NotificationChannel(CHANNEL, "Downloads", NotificationManager.IMPORTANCE_LOW)
                        .apply { description = "Films saving to this device" }
                )
            }
            val open = PendingIntent.getActivity(
                context,
                0,
                Intent(context, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            @Suppress("DEPRECATION")
            val b = if (Build.VERSION.SDK_INT >= 26) {
                Notification.Builder(context, CHANNEL)
            } else {
                Notification.Builder(context)
            }
            return b.setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle(title.ifEmpty { "Downloading" })
                .setContentText(text)
                .setContentIntent(open)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .setProgress(100, progress.coerceIn(0, 100), progress < 0)
                .build()
        }
    }

    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val n = build(
            this,
            intent?.getStringExtra("title") ?: "",
            intent?.getStringExtra("text") ?: "",
            intent?.getIntExtra("progress", -1) ?: -1,
        )
        try {
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(ID, n)
            }
            running = true
        } catch (e: Exception) {
            stopSelf()
            return START_NOT_STICKY
        }
        hold()
        return START_NOT_STICKY
    }

    // The screen going off mustn't stop the connection.
    private fun hold() {
        if (wake == null) {
            wake = (getSystemService(Context.POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "watcher:downloads")
                .apply { setReferenceCounted(false); acquire(6 * 60 * 60 * 1000L) }
        }
        if (wifi == null) {
            @Suppress("DEPRECATION")
            wifi = (applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
                .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "watcher:downloads")
                .apply { setReferenceCounted(false); acquire() }
        }
    }

    // Android 15 gives a data-sync service six hours a day.
    override fun onTimeout(startId: Int, fgsType: Int) {
        stopSelf()
    }

    override fun onDestroy() {
        running = false
        wake?.let { if (it.isHeld) it.release() }
        wifi?.let { if (it.isHeld) it.release() }
        wake = null
        wifi = null
        super.onDestroy()
    }
}
