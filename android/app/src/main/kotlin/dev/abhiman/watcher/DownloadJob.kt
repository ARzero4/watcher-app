package dev.abhiman.watcher

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.Build
import androidx.annotation.RequiresApi
import java.io.File

// From Android 14, what keeps the app running while films download: a job the viewer started
// (a "user-initiated data transfer"), with the downloads' progress in its notification. Unlike
// the service (DownloadService), Android gives it no daily limit in the background, and it waits
// for its network itself: on Wi-Fi only, Android stops it when Wi-Fi goes and starts it again
// once it's back, with Watcher in the background or not. The downloading itself stays in Dart,
// as with the service.
@RequiresApi(34)
class DownloadJob : JobService() {
    companion object {
        private const val JOB = 4109
        // Whether Dart is up, with the downloads in it (MainActivity says). A job started after
        // Android closed the app has nothing to keep going.
        @Volatile var dartRunning = false
        // Told when the job starts, so Dart looks at the network again and the queue moves.
        var started: (() -> Unit)? = null
        private var instance: DownloadJob? = null
        private var params: JobParameters? = null
        // What the notification says now, for a job that starts later.
        private var title = ""
        private var text = ""
        private var progress = -1
        private var busy = true

        // False when Android won't take the job (it's asked from the background, say); the
        // service is tried then.
        fun show(
            context: Context,
            title: String,
            text: String,
            progress: Int,
            busy: Boolean,
            idle: Boolean,
            wifiOnly: Boolean,
        ): Boolean {
            this.title = title
            this.text = text
            this.progress = progress
            this.busy = busy
            val scheduler = context.getSystemService(JobScheduler::class.java) ?: return false
            val pending = scheduler.getPendingJob(JOB)
            val onWifi = pending?.requiredNetwork
                ?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
            // Asked for afresh when there's none, or when Wi-Fi only was turned on or off since.
            if (pending == null || !pending.isUserInitiated || onWifi != wifiOnly) {
                val job = JobInfo.Builder(JOB, ComponentName(context, DownloadJob::class.java))
                    .setUserInitiated(true)
                    .setRequiredNetworkType(
                        if (wifiOnly) JobInfo.NETWORK_TYPE_UNMETERED else JobInfo.NETWORK_TYPE_ANY
                    )
                    .build()
                val taken = try {
                    scheduler.schedule(job) == JobScheduler.RESULT_SUCCESS
                } catch (e: Exception) {
                    false
                }
                if (!taken) return false
            }
            val manager = DownloadService.manager(context)
            val running = instance
            if (running != null && params != null) {
                manager.cancel(DownloadService.WAIT_ID)
                manager.notify(DownloadService.ID, DownloadService.build(context, title, text, progress))
                running.hold()
            } else if (idle) {
                // Not running while Wi-Fi is away: an ordinary notification says what waits.
                manager.notify(
                    DownloadService.WAIT_ID,
                    DownloadService.build(
                        context,
                        title,
                        "$text. They carry on by themselves once it's back.",
                        -2,
                        false,
                    ),
                )
            } else {
                manager.cancel(DownloadService.WAIT_ID)
            }
            return true
        }

        // Nothing left to download: the job ends, or is never started.
        fun stop(context: Context) {
            val scheduler = context.getSystemService(JobScheduler::class.java) ?: return
            if (scheduler.getPendingJob(JOB) == null) return
            val running = instance
            val p = params
            instance = null
            params = null
            running?.release()
            if (running != null && p != null) running.jobFinished(p, false)
            scheduler.cancel(JOB)
        }
    }

    private var wifi: WifiManager.WifiLock? = null

    override fun onStartJob(params: JobParameters): Boolean {
        val manager = DownloadService.manager(this)
        // Android closed the app since the job was asked for, and its downloads with it.
        if (!dartRunning) {
            manager.notify(
                DownloadService.WAIT_ID,
                DownloadService.build(this, title, "Open Watcher to carry on downloading.", -2, false),
            )
            return false
        }
        instance = this
        Companion.params = params
        setNotification(
            params,
            DownloadService.ID,
            DownloadService.build(this, title, text, progress),
            JobService.JOB_END_NOTIFICATION_POLICY_REMOVE,
        )
        manager.cancel(DownloadService.WAIT_ID)
        hold()
        started?.invoke()
        return true
    }

    // Android stopped the job. Wi-Fi going, or Android short of room, starts it again once it
    // can. Stopped by the viewer from Android's list of running apps, it stays stopped, and Dart
    // is told by a note in the app's files (lib/android/host.dart looks for it with each update),
    // so the queue pauses with the reason shown rather than carrying on unseen.
    override fun onStopJob(params: JobParameters): Boolean {
        if (instance === this) {
            instance = null
            Companion.params = null
        }
        release()
        val reason = params.stopReason
        if (reason == JobParameters.STOP_REASON_USER) {
            try {
                File(filesDir, "downloads-timed-out").writeText("user")
            } catch (e: Exception) {
                // The queue carries on until Android stops the app.
            }
            return false
        }
        return reason != JobParameters.STOP_REASON_CANCELLED_BY_APP
    }

    // The screen going off mustn't slow the connection while anything downloads; Android keeps
    // the phone awake for a running job itself. Nothing is held while the queue only waits.
    private fun hold() {
        if (!busy) {
            release()
            return
        }
        @Suppress("DEPRECATION")
        val f = wifi ?: (applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
            .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "watcher:downloads")
            .apply { setReferenceCounted(false) }
            .also { wifi = it }
        if (!f.isHeld) f.acquire()
    }

    private fun release() {
        wifi?.let { if (it.isHeld) it.release() }
        wifi = null
    }

    override fun onDestroy() {
        release()
        super.onDestroy()
    }
}
