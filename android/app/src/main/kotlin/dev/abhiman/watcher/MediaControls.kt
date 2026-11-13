package dev.abhiman.watcher

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

// Android's own media controls for the film playing, over the "watcher/media" channel: headphone
// and Bluetooth buttons (one press plays or pauses, two go to the next episode), the lock screen,
// a watch or a car, and a TV remote's media keys, also in picture in picture and with the screen
// off. The player says what's playing ("show") and when it stops ("clear"); presses come back to
// Dart as "command". Headphones taken out, or a Bluetooth headset gone, come back as
// "headphonesOut", for the player to pause.
class MediaControls(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "watcher/media")
    private var session: MediaSession? = null
    private var noisyHeard = false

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
                    )
                    result.success(null)
                }
                "clear" -> {
                    clear()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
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
            if (Build.VERSION.SDK_INT >= 33) {
                activity.registerReceiver(noisy, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                activity.registerReceiver(noisy, filter)
            }
            noisyHeard = true
        }
        return made
    }

    private fun show(
        title: String,
        subtitle: String,
        duration: Long,
        position: Long,
        playing: Boolean,
        hasNext: Boolean,
        hasPrevious: Boolean,
    ) {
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
                .setState(
                    if (playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                    position,
                    if (playing) 1f else 0f,
                )
                .build()
        )
        if (!s.isActive) s.isActive = true
    }

    fun clear() {
        session?.let {
            it.isActive = false
            it.release()
        }
        session = null
        if (noisyHeard) {
            try {
                activity.unregisterReceiver(noisy)
            } catch (e: Exception) {
                // Already gone.
            }
            noisyHeard = false
        }
    }
}
