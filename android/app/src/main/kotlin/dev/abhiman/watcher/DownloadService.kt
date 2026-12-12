package dev.abhiman.watcher

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import java.io.File

// Keeps the app running while films download, with their progress in a notification. The
// downloading itself stays in Dart; this only stops Android from pausing or ending the app
// once it's in the background.
class DownloadService : Service() {
    companion object {
        private const val CHANNEL = "downloads"
        // Set on the notification's tap, so the app opens on Downloads (MainActivity).
        const val OPEN_DOWNLOADS = "dev.abhiman.watcher.OPEN_DOWNLOADS"
        // The notification of the service, or of the job that does its work from Android 14
        // (DownloadJob).
        const val ID = 4107
        // An ordinary notification, for what waits while neither is running.
        const val WAIT_ID = 4108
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
        // The notification channel, made once in the app's life rather than with every update.
        @Volatile private var channelMade = false
        // Finished downloads are told on a channel of their own, which the viewer can turn off
        // apart from the progress.
        private const val DONE_CHANNEL = "finished"
        @Volatile private var doneChannelMade = false
        // The notification's buttons: Pause all is sent to MainActivity's receiver as a broadcast;
        // Resume opens MainActivity, with the seal under RESUME_ALL.
        const val PAUSE_ALL = "dev.abhiman.watcher.DOWNLOADS_PAUSE"
        const val RESUME_ALL = "dev.abhiman.watcher.DOWNLOADS_RESUME"
        const val TOKEN = "token"
        // A press carries this, made afresh each time the app starts: a broadcast from another
        // app, which can't know it, is ignored.
        val token: String = java.util.UUID.randomUUID().toString()
        // Whether the notification shows Pause all: while anything downloads or waits its turn.
        @Volatile private var canPause = false

        // [idle]: nothing can move until something outside the app changes (Wi-Fi coming back).
        fun show(
            context: Context,
            active: Boolean,
            title: String,
            text: String,
            progress: Int,
            busy: Boolean,
            idle: Boolean = false,
            wifiOnly: Boolean = false,
            pause: Boolean = false,
        ) {
            canPause = pause
            if (!active) {
                manager(context).cancel(WAIT_ID)
                if (Build.VERSION.SDK_INT >= 34) DownloadJob.stop(context)
                stop(context)
                return
            }
            // From Android 14 a job the viewer started keeps the downloads going instead, with
            // no daily limit, and waits for Wi-Fi by itself (DownloadJob). The service is only
            // for when Android won't take the job.
            if (Build.VERSION.SDK_INT >= 34 &&
                DownloadJob.show(context, title, text, progress, idle, wifiOnly)
            ) {
                stop(context)
                return
            }
            // Android 15 gives a data-sync service six hours a day in the background, counted
            // while it only waits too, so waiting for Wi-Fi all afternoon would leave nothing for
            // the downloads once it's back. The service stops while nothing can move, and an
            // ordinary notification says what waits. Android won't start the service again from
            // the background, so they carry on when Watcher is opened on Wi-Fi, or with any
            // connection (or at once, if it's open when that comes back).
            if (idle && Build.VERSION.SDK_INT >= 35) {
                stop(context)
                val back = if (wifiOnly) "on Wi-Fi" else "once it's back"
                manager(context).notify(
                    WAIT_ID,
                    build(context, title, "$text. They carry on when you open Watcher $back.", -2, false),
                )
                return
            }
            this.busy = busy
            if (running) {
                // Already in the foreground: the notification changes, and the locks follow
                // whether anything downloads. The service's own notification says it all now.
                manager(context).cancel(WAIT_ID)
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
                manager(context).cancel(WAIT_ID)
            } catch (e: Exception) {
                starting = false
                // Android refuses a new foreground service from the background (from Android 12).
                // The downloads carry on while Android lets the app run, the next update tries
                // again, and the notification says how to make sure they finish.
                manager(context).notify(
                    WAIT_ID,
                    build(context, title, "Open Watcher to carry on downloading.", -2, false),
                )
            }
        }

        // Stops the service, or has it stop itself as soon as it's started when it's on its way.
        private fun stop(context: Context) {
            if (running) context.stopService(Intent(context, DownloadService::class.java))
            else if (starting) stopAsked = true
        }

        fun manager(context: Context) =
            context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        private fun button(context: Context, what: String, label: String, icon: Int): Notification.Action {
            val press = PendingIntent.getBroadcast(
                context,
                what.hashCode(),
                Intent(what).setPackage(context.packageName).putExtra(TOKEN, token),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            return Notification.Action.Builder(Icon.createWithResource(context, icon), label, press).build()
        }

        // Everything was paused from the notification: an ordinary one stays, with Resume, so
        // they can be carried on from there too. Swiped away, nothing changes. The notification
        // outlives the app when Android closes it, so Resume opens Watcher on Downloads and
        // resumes them there (MainActivity's openDownloads), rather than speak to a receiver
        // that's gone with the app. It carries the seal, so no other app can ask the same.
        fun paused(context: Context, title: String, text: String) {
            val n = build(context, title, text, -2, false)
            val resume = PendingIntent.getActivity(
                context,
                RESUME_ALL.hashCode(),
                Intent(context, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    .putExtra(OPEN_DOWNLOADS, true)
                    .putExtra(RESUME_ALL, WatchNext.seal(context)),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            manager(context).notify(
                WAIT_ID,
                Notification.Builder.recoverBuilder(context, n)
                    .setSmallIcon(android.R.drawable.ic_media_pause)
                    .setAutoCancel(true)
                    .setActions(
                        Notification.Action.Builder(
                            Icon.createWithResource(context, android.R.drawable.ic_media_play),
                            "Resume",
                            resume,
                        ).build(),
                    )
                    .build(),
            )
        }

        // A download finished: "Downloaded: <title>", which opens its player ([place], checked by
        // Dart as a tap on the TV's row is) and goes once tapped.
        fun finished(context: Context, key: String, title: String, place: String) {
            if (Build.VERSION.SDK_INT >= 26 && !doneChannelMade) {
                manager(context).createNotificationChannel(
                    NotificationChannel(DONE_CHANNEL, "Finished downloads", NotificationManager.IMPORTANCE_DEFAULT)
                        .apply { description = "A film or episode has finished downloading" }
                )
                doneChannelMade = true
            }
            val open = PendingIntent.getActivity(
                context,
                key.hashCode(),
                Intent(context, MainActivity::class.java)
                    .setAction(WatchNext.OPEN_PLACE)
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    .putExtra(WatchNext.PLACE, place)
                    .putExtra(WatchNext.SEAL, WatchNext.seal(context)),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            @Suppress("DEPRECATION")
            val b = if (Build.VERSION.SDK_INT >= 26) {
                Notification.Builder(context, DONE_CHANNEL)
            } else {
                Notification.Builder(context)
            }
            b.setSmallIcon(android.R.drawable.stat_sys_download_done)
                .setContentTitle("Downloaded: $title")
                .setContentText("Tap to play it.")
                .setContentIntent(open)
                .setAutoCancel(true)
            try {
                manager(context).notify("done:$key", ID, b.build())
            } catch (e: Exception) {
                // Notifications not allowed: the Downloads page shows it all the same.
            }
        }

        fun build(
            context: Context,
            title: String,
            text: String,
            progress: Int,
            ongoing: Boolean = true,
        ): Notification {
            if (Build.VERSION.SDK_INT >= 26 && !channelMade) {
                manager(context).createNotificationChannel(
                    NotificationChannel(CHANNEL, "Downloads", NotificationManager.IMPORTANCE_LOW)
                        .apply { description = "Films saving to this device" }
                )
                channelMade = true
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
                .setOngoing(ongoing)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
            // -1 is a bar with no end known yet; below that, no bar, as nothing is moving.
            if (progress >= -1) b.setProgress(100, progress.coerceIn(0, 100), progress < 0)
            if (ongoing && canPause) {
                b.addAction(button(context, PAUSE_ALL, "Pause all", android.R.drawable.ic_media_pause))
            }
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
    // waits. The Wi-Fi lock only before Android 14, where the high-performance one still keeps
    // Wi-Fi out of power saving; from 14 it does nothing (and the service is only the fallback
    // for when Android won't take the downloads' job there).
    private fun hold() {
        if (!busy) {
            release()
            return
        }
        // Held six hours at a time, so a queue stuck for good can't drain the battery. One still
        // busy when they lapse takes it again at its next update, a second or so later.
        val w = wake ?: (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "watcher:downloads")
            .apply { setReferenceCounted(false) }
            .also { wake = it }
        if (!w.isHeld) w.acquire(6 * 60 * 60 * 1000L)
        if (Build.VERSION.SDK_INT >= 34) return
        @Suppress("DEPRECATION")
        val f = wifi ?: (applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
            .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "watcher:downloads")
            .apply { setReferenceCounted(false) }
            .also { wifi = it }
        if (!f.isHeld) f.acquire()
    }

    // Android 15 gives a data-sync service six hours a day, then it must stop. Dart is told by a
    // note in the app's files (lib/android/host.dart looks for it with each update), so the queue
    // pauses with the reason shown rather than carrying on unseen until Android stops the app.
    override fun onTimeout(startId: Int, fgsType: Int) {
        try {
            File(filesDir, "downloads-timed-out").writeText(System.currentTimeMillis().toString())
        } catch (e: Exception) {
            // The queue carries on, and stops when Android stops the app.
        }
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
