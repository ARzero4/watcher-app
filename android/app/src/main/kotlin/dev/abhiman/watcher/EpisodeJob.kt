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
import android.util.Log
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

// Once a day, a look for new episodes of the series the viewer follows. Android runs it on Wi-Fi
// or another connection that costs nothing and with the battery not low. While Watcher runs, Dart
// does the looking (lib/android/new_episodes.dart, which may fetch the catalogue's daily patch);
// when it doesn't (swiped away, after a restart), the job starts an engine of its own with no
// screen at lib/android/episode_check.dart, which looks at the catalogue already on the phone and
// fetches nothing. It's let go when the alerts are turned off or the viewer signs out.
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

    private val main = Handler(Looper.getMainLooper())
    // The engine started for this run when Watcher wasn't running, and whether the run is over.
    private var engine: FlutterEngine? = null
    private var finished = true

    override fun onStartJob(params: JobParameters): Boolean {
        finished = false
        val done = {
            main.post { finish(params, true) }
            Unit
        }
        val ask = look
        if (ask != null) main.post { ask(done) } else main.post { lookAlone(done) }
        // A look that never answers is let go after a few minutes.
        main.postDelayed({ done() }, 3 * 60 * 1000L)
        return true
    }

    private fun finish(params: JobParameters, tell: Boolean) {
        if (finished) return
        finished = true
        main.removeCallbacksAndMessages(null)
        engine?.let {
            try {
                it.destroy()
            } catch (e: Exception) {
                // Already gone.
            }
        }
        engine = null
        if (tell) jobFinished(params, false)
    }

    // Watcher isn't running: Dart's look, in an engine with no screen and no plugins (it needs
    // none: the files folder is passed to it), which tells what to notify and when it's done.
    private fun lookAlone(done: () -> Unit) {
        if (finished) return
        try {
            val loader = FlutterInjector.instance().flutterLoader()
            loader.startInitialization(applicationContext)
            loader.ensureInitializationCompleteAsync(applicationContext, null, main) {
                if (finished) return@ensureInitializationCompleteAsync
                try {
                    val made = FlutterEngine(applicationContext, null, false)
                    engine = made
                    MethodChannel(made.dartExecutor.binaryMessenger, "watcher/episodes")
                        .setMethodCallHandler { call, result ->
                            when (call.method) {
                                "newEpisodes" -> {
                                    show(
                                        this,
                                        call.argument<String>("title") ?: "",
                                        call.argument<String>("text") ?: "",
                                        call.argument<String>("place") ?: "",
                                    )
                                    result.success(null)
                                }
                                "done" -> {
                                    result.success(null)
                                    done()
                                }
                                else -> result.notImplemented()
                            }
                        }
                    made.dartExecutor.executeDartEntrypoint(
                        DartExecutor.DartEntrypoint(
                            loader.findAppBundlePath(),
                            "package:watcher/android/episode_check.dart",
                            "episodeCheck",
                        ),
                        listOf(filesDir.path),
                    )
                } catch (e: Exception) {
                    Log.w("watcher", "New episodes: no engine ($e)")
                    done()
                }
            }
        } catch (e: Exception) {
            Log.w("watcher", "New episodes: Flutter didn't start ($e)")
            done()
        }
    }

    // Android stopped the job (the network or battery condition went): the engine goes, and the
    // look comes at the next run.
    override fun onStopJob(params: JobParameters): Boolean {
        finish(params, false)
        return false
    }
}
