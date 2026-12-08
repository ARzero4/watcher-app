package dev.abhiman.watcher

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

// Android's own media controls for the film playing, over the "watcher/media" channel: headphone
// and Bluetooth buttons (one press plays or pauses, two go to the next episode), the lock screen,
// a watch or a car, and a TV remote's media keys, also in picture in picture and with the screen
// off. The player says what's playing ("show") and when it stops ("clear"); presses come back to
// Dart as "command". Headphones taken out, or a Bluetooth headset gone, come back as
// "headphonesOut", for the player to pause.
//
// The film also takes Android's audio focus as it starts playing, as other players do: a phone
// call, or another app starting its sound, pauses it ("pause", as from the lock screen). After a
// call or a voice assistant (a loss Android says is for a moment), it plays on by itself
// ("play"), unless the viewer played or closed it meanwhile. A short sound that lets it play
// quieter (a notification, directions) has Android lower its sound by itself, from Android 8;
// before that the player is told ("duck", true) to lower its own until the focus comes back
// ("duck", false). Closing the player gives the focus back.
//
// While the player is open, a media notification goes with the session: from Android 13 it's what
// puts the film's controls on the lock screen and in Quick Settings, and before that its own
// buttons (previous, play or pause, next) do the same. A tap on it brings Watcher back.
class MediaControls(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "watcher/media")
    private var session: MediaSession? = null
    private var noisyHeard = false
    private val audio = activity.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    // Whether the film plays, as the player last said.
    private var playing = false
    private var focused = false
    // Paused here for another app's sound for a moment, to play on once it's over.
    private var pausedForOther = false
    // Android 7 and before: the player was told to play quieter for another app's short sound.
    private var ducked = false
    // A pause sent from here that the player hasn't said back yet: until it does, its word that
    // the film plays is from before, and isn't the viewer playing it again.
    private var pauseSent = false
    private var request: AudioFocusRequest? = null
    // What the notification last showed, so it's posted again only when that changes.
    private var notified: String? = null
    private var lastNote: Notification? = null
    // The sound may carry on in the background (PlaybackService), as the viewer asked.
    private var keep = false
    // A press carries this, made afresh each run: a broadcast from another app is ignored.
    private val token = java.util.UUID.randomUUID().toString()

    private val buttons = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.getStringExtra(TOKEN) != token) return
            when (intent.action) {
                PLAY -> send("play")
                PAUSE -> send("pause")
                NEXT -> send("next")
                PREVIOUS -> send("previous")
            }
        }
    }

    companion object {
        private const val NOTE_ID = 4110
        private const val NOTE_CHANNEL = "playback"
        private const val PLAY_ON_ID = 4113
        private const val PLAY_ON_CHANNEL = "play_on"
        private const val PLAY = "dev.abhiman.watcher.MEDIA_PLAY"
        private const val PAUSE = "dev.abhiman.watcher.MEDIA_PAUSE"
        private const val NEXT = "dev.abhiman.watcher.MEDIA_NEXT"
        private const val PREVIOUS = "dev.abhiman.watcher.MEDIA_PREVIOUS"
        private const val TOKEN = "token"
    }

    private val focusChange = AudioManager.OnAudioFocusChangeListener { change ->
        when (change) {
            AudioManager.AUDIOFOCUS_LOSS -> {
                // For good (another app plays now): paused, and the focus let go.
                pausedForOther = false
                duck(false)
                abandonFocus()
                pauseForOther()
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> if (playing) {
                pausedForOther = true
                pauseForOther()
            }
            // Android 8 on lowers the sound itself; before that the player lowers its own.
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK ->
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) duck(true)
            AudioManager.AUDIOFOCUS_GAIN -> {
                duck(false)
                if (pausedForOther) {
                    pausedForOther = false
                    if (!playing) send("play")
                }
            }
        }
    }

    private val noisy = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                channel.invokeMethod("headphonesOut", null)
            }
        }
    }

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "show" -> {
                    show(
                        call.argument<String>("title") ?: "",
                        call.argument<String>("subtitle") ?: "",
                        (call.argument<Number>("duration") ?: 0).toLong(),
                        (call.argument<Number>("position") ?: 0).toLong(),
                        call.argument<Boolean>("playing") == true,
                        call.argument<Boolean>("hasNext") == true,
                        call.argument<Boolean>("hasPrevious") == true,
                        // The playback speed; an older player says none, at 1x.
                        (call.argument<Number>("rate") ?: 1).toFloat().takeIf { it > 0f } ?: 1f,
                    )
                    result.success(null)
                }
                "clear" -> {
                    clear()
                    result.success(null)
                }
                // Whether the sound may carry on with the screen off or Watcher left (asked for
                // in the player's settings), for the player open now.
                "keepSound" -> {
                    keepSound(call.argument<Boolean>("on") == true)
                    result.success(null)
                }
                // Another of the person's devices asked this one to play a film while Watcher
                // wasn't showing, which Android doesn't let an app come forward for by itself.
                "askToOpen" -> {
                    askToOpen(call.argument<String>("title") ?: "", call.argument<String>("place") ?: "")
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    // "Tap to play <title>": a tap opens Watcher at [place] (a film's player), as a title in the
    // TV's Continue watching row does (MainActivity's openPlace, which Dart checks).
    private fun askToOpen(title: String, place: String) {
        if (place.isEmpty()) return
        val manager = activity.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        try {
            if (Build.VERSION.SDK_INT >= 26) {
                manager.createNotificationChannel(
                    NotificationChannel(PLAY_ON_CHANNEL, "Played from your other devices", NotificationManager.IMPORTANCE_HIGH)
                        .apply { description = "A film your phone or computer asked this device to play" }
                )
            }
            val open = PendingIntent.getActivity(
                activity,
                PLAY_ON_ID,
                Intent(activity, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    .setAction(WatchNext.OPEN_PLACE)
                    .putExtra(WatchNext.PLACE, place)
                    .putExtra(WatchNext.SEAL, WatchNext.seal(activity)),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            @Suppress("DEPRECATION")
            val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(activity, PLAY_ON_CHANNEL)
            else Notification.Builder(activity).setPriority(Notification.PRIORITY_HIGH)
            b.setSmallIcon(android.R.drawable.ic_media_play)
                .setContentTitle(if (title.isEmpty()) "Tap to play" else "Tap to play $title")
                .setContentText("Asked from your other device")
                .setContentIntent(open)
                .setAutoCancel(true)
            manager.notify(PLAY_ON_ID, b.build())
        } catch (e: Exception) {
            // Notifications not allowed: it waits until Watcher is opened.
        }
    }

    private fun duck(on: Boolean) {
        if (ducked == on) return
        ducked = on
        activity.runOnUiThread { channel.invokeMethod("duck", on) }
    }

    private fun send(command: String, position: Long? = null) {
        activity.runOnUiThread {
            channel.invokeMethod(
                "command",
                if (position == null) mapOf("key" to command)
                else mapOf("key" to command, "position" to position),
            )
        }
    }

    private fun open(): MediaSession {
        session?.let { return it }
        val made = MediaSession(activity, "Watcher")
        made.setCallback(object : MediaSession.Callback() {
            override fun onPlay() = send("play")
            override fun onPause() = send("pause")
            override fun onStop() = send("pause")
            override fun onSkipToNext() = send("next")
            override fun onSkipToPrevious() = send("previous")
            override fun onFastForward() = send("forward")
            override fun onRewind() = send("rewind")
            override fun onSeekTo(pos: Long) = send("seek", pos)
        })
        session = made
        if (!noisyHeard) {
            val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
            val pressed = IntentFilter().apply {
                for (a in listOf(PLAY, PAUSE, NEXT, PREVIOUS)) addAction(a)
            }
            if (Build.VERSION.SDK_INT >= 33) {
                activity.registerReceiver(noisy, filter, Context.RECEIVER_NOT_EXPORTED)
                activity.registerReceiver(buttons, pressed, Context.RECEIVER_NOT_EXPORTED)
            } else {
                activity.registerReceiver(noisy, filter)
                activity.registerReceiver(buttons, pressed)
            }
            noisyHeard = true
        }
        return made
    }

    private fun pauseForOther() {
        if (!playing) return
        pauseSent = true
        send("pause")
    }

    // The player says whether the film plays. Playing, it needs the focus; played again by the
    // viewer while paused for a call, it plays on, and isn't played again once the call ends.
    private fun heardPlaying(now: Boolean) {
        if (!now) {
            pauseSent = false
        } else if (!pauseSent) {
            pausedForOther = false
            if (!focused) requestFocus()
        }
        playing = now
    }

    private fun requestFocus() {
        val granted = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val r = request ?: AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                            .build()
                    )
                    .setOnAudioFocusChangeListener(focusChange, Handler(Looper.getMainLooper()))
                    .build()
                    .also { request = it }
                audio.requestAudioFocus(r)
            } else {
                @Suppress("DEPRECATION")
                audio.requestAudioFocus(focusChange, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
            }
        } catch (e: Exception) {
            AudioManager.AUDIOFOCUS_REQUEST_FAILED
        }
        // Refused (a call is on): the film plays all the same, as the viewer asked, and it's
        // asked for again the next time it starts.
        focused = granted == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }

    private fun abandonFocus() {
        focused = false
        duck(false)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                request?.let { audio.abandonAudioFocusRequest(it) }
            } else {
                @Suppress("DEPRECATION")
                audio.abandonAudioFocus(focusChange)
            }
        } catch (e: Exception) {
            // Already gone.
        }
    }

    private fun show(
        title: String,
        subtitle: String,
        duration: Long,
        position: Long,
        playing: Boolean,
        hasNext: Boolean,
        hasPrevious: Boolean,
        rate: Float,
    ) {
        heardPlaying(playing)
        val s = open()
        s.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, title)
                .putString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE, title)
                .putString(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE, subtitle)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, subtitle)
                .putLong(MediaMetadata.METADATA_KEY_DURATION, duration)
                .build()
        )
        var actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_SEEK_TO or
            PlaybackState.ACTION_FAST_FORWARD or PlaybackState.ACTION_REWIND or
            PlaybackState.ACTION_STOP
        if (hasNext) actions = actions or PlaybackState.ACTION_SKIP_TO_NEXT
        if (hasPrevious) actions = actions or PlaybackState.ACTION_SKIP_TO_PREVIOUS
        s.setPlaybackState(
            PlaybackState.Builder()
                .setActions(actions)
                // Android moves the position on by itself at this speed from when it's told, so
                // the lock screen's time keeps up with a film played faster or slower.
                .setState(
                    if (playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                    position,
                    if (playing) rate else 0f,
                )
                .build()
        )
        if (!s.isActive) s.isActive = true
        notify(s, title, subtitle, playing, hasNext, hasPrevious)
    }

    private fun press(what: String, label: String, icon: Int): Notification.Action {
        val pi = PendingIntent.getBroadcast(
            activity,
            what.hashCode(),
            Intent(what).setPackage(activity.packageName).putExtra(TOKEN, token),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return Notification.Action.Builder(Icon.createWithResource(activity, icon), label, pi).build()
    }

    private fun notify(
        s: MediaSession,
        title: String,
        subtitle: String,
        playing: Boolean,
        hasNext: Boolean,
        hasPrevious: Boolean,
    ) {
        // The phone is kept awake for the sound only while it plays (PlaybackService).
        PlaybackService.playing(playing)
        val now = listOf(title, subtitle, playing, hasNext, hasPrevious).joinToString("\u0000")
        if (now == notified) return
        val manager = activity.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        try {
            if (Build.VERSION.SDK_INT >= 26) {
                manager.createNotificationChannel(
                    NotificationChannel(NOTE_CHANNEL, "Playing now", NotificationManager.IMPORTANCE_LOW)
                        .apply {
                            description = "The film playing, with its controls"
                            setShowBadge(false)
                        }
                )
            }
            val actions = listOfNotNull(
                if (hasPrevious) press(PREVIOUS, "Previous episode", android.R.drawable.ic_media_previous) else null,
                if (playing) press(PAUSE, "Pause", android.R.drawable.ic_media_pause)
                else press(PLAY, "Play", android.R.drawable.ic_media_play),
                if (hasNext) press(NEXT, "Next episode", android.R.drawable.ic_media_next) else null,
            )
            val open = PendingIntent.getActivity(
                activity,
                NOTE_ID,
                Intent(activity, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            @Suppress("DEPRECATION")
            val b = if (Build.VERSION.SDK_INT >= 26) {
                Notification.Builder(activity, NOTE_CHANNEL)
            } else {
                Notification.Builder(activity)
            }
            b.setSmallIcon(android.R.drawable.ic_media_play)
                .setContentTitle(title)
                .setContentText(subtitle)
                .setContentIntent(open)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setOngoing(playing)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .setActions(*actions.toTypedArray())
                .setStyle(
                    Notification.MediaStyle()
                        .setMediaSession(s.sessionToken)
                        .setShowActionsInCompactView(*actions.indices.toList().toIntArray())
                )
            val n = b.build()
            manager.notify(NOTE_ID, n)
            notified = now
            lastNote = n
            // Started as the film starts playing, with Watcher on screen, as Android requires.
            if (keep && playing) PlaybackService.start(activity, NOTE_ID, n)
        } catch (e: Exception) {
            // Notifications refused: the session's controls still work where Android shows them.
        }
    }

    private fun keepSound(on: Boolean) {
        keep = on
        val n = lastNote
        if (on && playing && n != null) {
            PlaybackService.start(activity, NOTE_ID, n)
        } else if (!on) {
            PlaybackService.stop(activity)
            // The service took its notification with it: shown again at the next word.
            notified = null
        }
    }

    fun clear() {
        keep = false
        PlaybackService.playing(false)
        PlaybackService.stop(activity)
        lastNote = null
        playing = false
        pausedForOther = false
        pauseSent = false
        if (focused) abandonFocus()
        if (notified != null) {
            try {
                (activity.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(NOTE_ID)
            } catch (e: Exception) {
                // Already gone.
            }
            notified = null
        }
        session?.let {
            it.isActive = false
            it.release()
        }
        session = null
        if (noisyHeard) {
            for (r in listOf(noisy, buttons)) {
                try {
                    activity.unregisterReceiver(r)
                } catch (e: Exception) {
                    // Already gone.
                }
            }
            noisyHeard = false
        }
    }
}
