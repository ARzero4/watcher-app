package dev.abhiman.watcher

import android.app.Notification
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager

// A film's sound carrying on with the screen off or Watcher left, on a phone, when the viewer has
// asked for it ("Keep playing sound with the screen off" in the player's settings). Android lets
// sound go on in the background only from a media-playback service started while Watcher is on
// screen, so MediaControls starts this one as the film starts playing and stops it when the
// player closes. Its notification is the player's media notification, with its controls. The
// playing itself stays in Dart.
class PlaybackService : Service() {
    companion object {
        // The notification to show, handed over as the service starts.
        @Volatile private var note: Notification? = null
        @Volatile private var noteId = 0
        @Volatile var running = false
            private set
        private var starting = false
        // Told to stop before Android handed the service its start: it shows its notification
        // as Android requires, then stops at once.
        private var stopAsked = false
        // Whether the film is playing now: the phone is kept awake only then. A paused film
        // in a pocket lets the phone sleep, and takes the lock again on Play.
        @Volatile private var playingNow = false
        @Volatile private var service: PlaybackService? = null

        fun playing(on: Boolean) {
            playingNow = on
            service?.let { s -> Handler(Looper.getMainLooper()).post { s.holdAwake(playingNow) } }
        }

        // False when Android refuses (asked from the background): the sound then stops with
        // Watcher as before.
        fun start(context: Context, id: Int, n: Notification): Boolean {
            note = n
            noteId = id
            stopAsked = false
            if (running || starting) return true
            return try {
                starting = true
                val intent = Intent(context, PlaybackService::class.java)
                if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent)
                else context.startService(intent)
                true
            } catch (e: Exception) {
                starting = false
                false
            }
        }

        fun stop(context: Context) {
            if (running) context.stopService(Intent(context, PlaybackService::class.java))
            else if (starting) stopAsked = true
        }
    }

    private var wake: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        starting = false
        val n = note
        if (n == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        try {
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(noteId, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
            } else {
                startForeground(noteId, n)
            }
        } catch (e: Exception) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (stopAsked) {
            stopAsked = false
            stopSelf()
            return START_NOT_STICKY
        }
        running = true
        service = this
        holdAwake(playingNow)
        return START_NOT_STICKY
    }

    // The phone kept awake enough to fetch and decode the sound with the screen off, while the
    // film plays; let go on pause, and after four hours at most, so a film left playing can't
    // drain the battery for good.
    private fun holdAwake(on: Boolean) {
        if (!running) return
        if (!on) {
            wake?.let { if (it.isHeld) it.release() }
            return
        }
        val lock = wake ?: (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "watcher:sound")
            .apply { setReferenceCounted(false) }
            .also { wake = it }
        if (!lock.isHeld) lock.acquire(4 * 60 * 60 * 1000L)
    }

    // Swiped away from recent apps: Dart, and the film, go with the screen.
    override fun onTaskRemoved(rootIntent: Intent?) {
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        running = false
        if (service === this) service = null
        wake?.let { if (it.isHeld) it.release() }
        wake = null
        super.onDestroy()
    }
}
