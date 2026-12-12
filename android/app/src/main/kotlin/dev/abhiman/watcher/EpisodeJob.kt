package dev.abhiman.watcher

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper

// Once a day, while Watcher is still running in the background, a look for new episodes of the
// series the viewer follows (lib/android/new_episodes.dart does the looking, in Dart). Android
// runs it on Wi-Fi or another connection that costs nothing (it may fetch the catalogue's daily
// patch) and with the battery not low; a run that finds Watcher closed does nothing, and the next
// start of Watcher looks instead. Nothing is started for it. It's let go when the alerts are
// turned off or the viewer signs out.
class EpisodeJob : JobService() {
    companion object {
        // 4111 ran on any network, mobile data included: let go for this one.
        private const val OLD_JOB = 4111
        private const val JOB = 4113
        private const val CHANNEL = "episodes"
        private const val NOTE_ID = 4112
        private const val DAY = 24 * 60 * 60 * 1000L
        // Set by MainActivity while Dart runs: has it look, and say when it's done.
        var look: ((done: () -> Unit) -> Unit)? = null

        fun schedule(context: Context) {
            val scheduler = context.getSystemService(JobScheduler::class.java) ?: return
            scheduler.cancel(OLD_JOB)
            if (scheduler.getPendingJob(JOB) != null) return
            val job = JobInfo.Builder(JOB, ComponentName(context, EpisodeJob::class.java))
                .setPeriodic(DAY)
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_UNMETERED)
                .setRequiresBatteryNotLow(true)
                .build()
            try {
                scheduler.schedule(job)
            } catch (e: Exception) {
                // Looked for at each start instead.
            }
        }

        fun cancel(context: Context) {
            val scheduler = context.getSystemService(JobScheduler::class.java) ?: return
            scheduler.cancel(OLD_JOB)
            scheduler.cancel(JOB)
        }

        // New episodes found: one notification, replacing any before it. [place] is a title's
        // page, checked by Dart as a tap on the TV's row is; empty opens Watcher as it was.
        fun show(context: Context, title: String, text: String, place: String) {
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            try {
                if (Build.VERSION.SDK_INT >= 26) {
                    manager.createNotificationChannel(
                        NotificationChannel(CHANNEL, "New episodes", NotificationManager.IMPORTANCE_DEFAULT)
                            .apply { description = "New episodes of the series you follow" }
                    )
                }
                val intent = Intent(context, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
                if (place.isNotEmpty()) {
                    intent.setAction(WatchNext.OPEN_PLACE)
                        .putExtra(WatchNext.PLACE, place)
                        .putExtra(WatchNext.SEAL, WatchNext.seal(context))
                }
                val open = PendingIntent.getActivity(
                    context,
                    NOTE_ID,
                    intent,
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                )
                @Suppress("DEPRECATION")
                val b = if (Build.VERSION.SDK_INT >= 26) {
                    Notification.Builder(context, CHANNEL)
                } else {
                    Notification.Builder(context)
                }
                b.setSmallIcon(android.R.drawable.ic_media_play)
                    .setContentTitle(title)
                    .setContentText(text)
                    .setStyle(Notification.BigTextStyle().bigText(text))
                    .setContentIntent(open)
                    .setAutoCancel(true)
                manager.notify(NOTE_ID, b.build())
            } catch (e: Exception) {
                // Notifications not allowed: nothing is told. The new episodes still show in the
                // app, on their series' pages and in Continue watching.
            }
        }
    }

    override fun onStartJob(params: JobParameters): Boolean {
        val ask = look ?: return false
        val main = Handler(Looper.getMainLooper())
        var finished = false
        val done = {
            main.post {
                if (!finished) {
                    finished = true
                    jobFinished(params, false)
                }
            }
            Unit
        }
        main.post { ask(done) }
        // A look that never answers is let go after a few minutes.
        main.postDelayed({ done() }, 3 * 60 * 1000L)
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean = false
}
