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
        // Set on the notification's tap, so the app opens on Downloads (MainActivity).
        const val OPEN_DOWNLOADS = "dev.abhiman.watcher.OPEN_DOWNLOADS"
        private const val ID = 4107
        private var running = false
        // Asked to start, but Android hasn't handed the service its start yet.
        private var starting = false
        // Told to stop in that gap. Stopping it then would break Android's promise that a
        // foreground service shows its notification, so the service stops itself once started.
        private var stopAsked = false
        // Whether anything is downloading now, or the queue only waits (for Wi-Fi, say). Waiting
        // keeps the service, so Android lets it carry on once it can, but not the locks.
        private var busy = true
        private var instance: DownloadService? = null

        fun show(
            context: Context,
            active: Boolean,
            title: String,
            text: String,
            progress: Int,
            busy: Boolean,
        ) {
            if (!active) {
                if (running) context.stopService(Intent(context, DownloadService::class.java))
                else if (starting) stopAsked = true
                return
            }
            this.busy = busy
            if (running) {
                // Already in the foreground: the notification changes, and the locks follow
                // whether anything downloads.
                instance?.hold()
                manager(context).notify(ID, build(context, title, text, progress))
                return
            }
            if (starting) {
                // On its way: it stays, and the next update after it starts shows this one.
                stopAsked = false
                return
            }
            val intent = Intent(context, DownloadService::class.java)
                .putExtra("title", title)
                .putExtra("text", text)
                .putExtra("progress", progress)
            try {
                starting = true
                if (Build.VERSION.SDK_INT >= 26) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (e: Exception) {
                starting = false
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
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    .putExtra(OPEN_DOWNLOADS, true),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            @Suppress("DEPRECATION")
            val b = if (Build.VERSION.SDK_INT >= 26) {
                Notification.Builder(context, CHANNEL)
            } else {
                Notification.Builder(context)
            }
            b.setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle(title.ifEmpty { "Downloading" })
                .setContentText(text)
                .setContentIntent(open)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
            // -1 is a bar with no end known yet; below that, no bar, as nothing is moving.
            if (progress >= -1) b.setProgress(100, progress.coerceIn(0, 100), progress < 0)
            return b.build()
        }
    }

    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        starting = false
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
        } catch (e: Exception) {
            stopAsked = false
            stopSelf()
            return START_NOT_STICKY
        }
        // The downloads finished, or were stopped, while it was starting: it goes straight away
        // rather than holding the locks for hours with nothing to do.
        if (stopAsked) {
            stopAsked = false
            stopSelf()
            return START_NOT_STICKY
        }
        running = true
        instance = this
        hold()
        return START_NOT_STICKY
    }

    // The screen going off mustn't stop the connection. Nothing is held while the queue only
    // waits.
    private fun hold() {
        if (!busy) {
            release()
            return
        }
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

    // Swiped away from recent apps: the app's Dart goes with its screen, so the downloads have
    // stopped and the notification would only stand still.
    override fun onTaskRemoved(rootIntent: Intent?) {
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    private fun release() {
        wake?.let { if (it.isHeld) it.release() }
        wifi?.let { if (it.isHeld) it.release() }
        wake = null
        wifi = null
    }

    override fun onDestroy() {
        running = false
        stopAsked = false
        if (instance === this) instance = null
        release()
        super.onDestroy()
    }
}
