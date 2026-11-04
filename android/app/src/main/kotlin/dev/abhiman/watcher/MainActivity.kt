package dev.abhiman.watcher

import android.Manifest
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.media.AudioManager
import android.media.MediaCodecInfo.CodecProfileLevel
import android.media.MediaCodecList
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Rational
import android.view.KeyEvent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

// Android's answers about an update being installed come back to the activity with this action.
private const val INSTALL_STATUS = "dev.abhiman.watcher.INSTALL_STATUS"

// Answers that didn't install (refused, failed) go to Dart on a channel of their own, as the
// "watcher/android" one already has its Dart handler in lib/android/host.dart.
private const val INSTALL_CHANNEL = "watcher/install"

// The activity is exported, so any app could send it an install answer. Each install carries a
// random token of its own, kept in the app's private settings so an answer that starts the app
// afresh still matches, and an answer without it is ignored.
private const val INSTALL_TOKEN = "dev.abhiman.watcher.INSTALL_TOKEN"
private const val PREFS = "watcher"

// What Dart can't reach on its own: the device's ID, picture in picture, screen brightness, the
// media volume and its buttons, links, the connection type, the downloads notification and
// installing updates.
// One channel, "watcher/android".
class MainActivity : FlutterActivity() {
    // The phone's media volume, which its volume buttons change too, as 0 to 1, and whether
    // it's muted. The player's volume is this one.
    private fun volume(): Map<String, Any> {
        val audio = getSystemService(AUDIO_SERVICE) as AudioManager
        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
        return mapOf(
            "level" to audio.getStreamVolume(AudioManager.STREAM_MUSIC).toDouble() / max,
            "muted" to audio.isStreamMute(AudioManager.STREAM_MUSIC),
        )
    }

    private var channel: MethodChannel? = null
    private var installs: MethodChannel? = null
    // Whether Dart has said it's listening for install answers on this engine.
    private var listening = false
    private var autoPip = false
    private var pipRatio = Rational(16, 9)
    private var network: ConnectivityManager.NetworkCallback? = null
    // Whether Dart has asked for a tap on the downloads notification, so later taps can be sent
    // straight to it, and a tap that came before that.
    private var askedDownloads = false
    private var downloadsWaiting = false
    // Told by the player: whether it's open, and whether its own boost is on.
    private var playerOpen = false
    private var boosted = false
    // The volume button whose press went to the player, so its repeats and release do too.
    private var taken: Int? = null
    private val main = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "watcher/android")
        channel = ch
        val install = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, INSTALL_CHANNEL)
        installs = install
        // Dart says when it's listening; an answer that came before that is handed over now.
        install.setMethodCallHandler { call, result ->
            if (call.method == "ready") {
                listening = true
                pendingStatus?.let { install.invokeMethod("installStatus", it) }
                pendingStatus = null
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "deviceId" -> result.success(
                    Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID) ?: ""
                )
                "model" -> result.success(model())
                // The screen's shorter side in dp, as Android's settings have it from the start,
                // before Flutter has measured its window.
                "smallestWidth" -> result.success(resources.configuration.smallestScreenWidthDp)
                // Back on Home leaves Watcher in the background, as Home does, rather than
                // ending it: downloads running in Dart carry on.
                "toBack" -> result.success(moveTaskToBack(true))
                // Listing every decoder takes a moment, so it's done off the main thread.
                "decoders" -> Thread {
                    val found = try { decoders() } catch (e: Exception) { emptyMap() }
                    main.post { result.success(found) }
                }.start()
                "nativeLibraryDir" -> result.success(applicationInfo.nativeLibraryDir)
                "launchSettings" -> result.success(launchSettings())
                "installApk" -> result.success(installApk(call.argument<String>("path") ?: ""))
                "openLink" -> {
                    val url = call.argument<String>("url") ?: ""
                    try {
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                "pip" -> {
                    autoPip = call.argument<Boolean>("auto") == true
                    val w = call.argument<Int>("width") ?: 16
                    val h = call.argument<Int>("height") ?: 9
                    pipRatio = ratio(w, h)
                    updatePip()
                    result.success(null)
                }
                "enterPip" -> result.success(enterPip())
                "brightness" -> result.success(brightness())
                "setBrightness" -> {
                    val value = (call.argument<Double>("value") ?: -1.0).toFloat()
                    val attributes = window.attributes
                    attributes.screenBrightness =
                        if (value < 0) WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                        else value.coerceIn(0.01f, 1f)
                    window.attributes = attributes
                    result.success(null)
                }
                "keepScreenOn" -> {
                    if (call.argument<Boolean>("on") == true) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        holdWifi(true)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        holdWifi(false)
                    }
                    result.success(null)
                }
                "volume" -> result.success(volume())
                "volumeKeys" -> {
                    playerOpen = call.argument<Boolean>("open") == true
                    boosted = playerOpen && call.argument<Boolean>("boosted") == true
                    result.success(null)
                }
                // Dart is listening now: a tap that started the app is handed over, and later
                // ones go straight to it.
                "downloadsAsked" -> {
                    askedDownloads = true
                    result.success(downloadsWaiting)
                    downloadsWaiting = false
                }
                "setVolume" -> {
                    val audio = getSystemService(AUDIO_SERVICE) as AudioManager
                    call.argument<Double>("level")?.let { level ->
                        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                        val index = (level.coerceIn(0.0, 1.0) * max).roundToInt()
                        audio.setStreamVolume(AudioManager.STREAM_MUSIC, index, 0)
                    }
                    call.argument<Boolean>("muted")?.let { muted ->
                        audio.adjustStreamVolume(
                            AudioManager.STREAM_MUSIC,
                            if (muted) AudioManager.ADJUST_MUTE else AudioManager.ADJUST_UNMUTE,
                            0,
                        )
                    }
                    result.success(null)
                }
                "wifi" -> result.success(onWifi())
                "askNotifications" -> {
                    if (Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                        PackageManager.PERMISSION_GRANTED
                    ) {
                        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 41)
                    }
                    result.success(null)
                }
                "downloads" -> {
                    DownloadService.show(
                        this,
                        call.argument<Boolean>("active") == true,
                        call.argument<String>("title") ?: "",
                        call.argument<String>("text") ?: "",
                        call.argument<Int>("progress") ?: -1,
                        call.argument<Boolean>("busy") != false,
                    )
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        watchNetwork()
    }

    override fun onDestroy() {
        holdWifi(false)
        network?.let {
            try {
                getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(it)
            } catch (e: Exception) {
                // Already gone.
            }
        }
        network = null
        channel = null
        installs = null
        listening = false
        askedDownloads = false
        playerOpen = false
        boosted = false
        // Closing for good takes Dart, and the downloads in it, with it: the notification and
        // its locks go too, rather than staying frozen.
        if (isFinishing) DownloadService.show(this, false, "", "", -1, false)
        super.onDestroy()
    }

    // Hands a downloaded update to Android's installer. The first time, Android asks to allow
    // installs from Watcher; after that it asks to confirm, and from Android 12 an app that
    // installed itself updates without asking at all.
    private fun installApk(path: String): String {
        val file = java.io.File(path)
        if (!file.isFile) return "missing"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
            startActivity(
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
            )
            return "permission"
        }
        val installer = packageManager.packageInstaller
        var created: Int? = null
        return try {
            val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
            params.setAppPackageName(packageName)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
            }
            val id = installer.createSession(params)
            created = id
            installer.openSession(id).use { session ->
                file.inputStream().use { input ->
                    session.openWrite("watcher.apk", 0, file.length()).use { out ->
                        input.copyTo(out)
                        session.fsync(out)
                    }
                }
                val token = java.util.UUID.randomUUID().toString()
                getSharedPreferences(PREFS, MODE_PRIVATE).edit().putString("installToken", token).commit()
                val status = Intent(this, MainActivity::class.java)
                    .setAction(INSTALL_STATUS)
                    .putExtra(INSTALL_TOKEN, token)
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
                session.commit(PendingIntent.getActivity(this, id, status, flags).intentSender)
            }
            "started"
        } catch (e: Exception) {
            // A half-written session would sit in the installer until it gives up on it.
            created?.let {
                try {
                    installer.abandonSession(it)
                } catch (e: Exception) {
                    // Already gone.
                }
            }
            "failed"
        }
    }

    // Android's answer can also start the app afresh, when it was closed meanwhile. A restart
    // after turning the phone, or opening it again from recent apps, brings back the same
    // answer, which has been dealt with already.
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val again = intent?.flags?.and(Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0
        if (savedInstanceState == null && !again) {
            installStatus(intent)
            openDownloads(intent)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        installStatus(intent)
        openDownloads(intent)
    }

    // A tap on the downloads notification opens Downloads. On a cold start Dart isn't listening
    // yet, so it waits until Dart asks.
    private fun openDownloads(intent: Intent?) {
        if (intent?.getBooleanExtra(DownloadService.OPEN_DOWNLOADS, false) != true) return
        intent.removeExtra(DownloadService.OPEN_DOWNLOADS)
        val dart = channel
        if (askedDownloads && dart != null) dart.invokeMethod("openDownloads", null)
        else downloadsWaiting = true
    }

    // While the player is open, the volume buttons go to it once they'd do nothing more on their
    // own: up with the media volume already at its top, down while the player's boost is on.
    // Otherwise they work as always. A held button steps the boost about four times a second,
    // and on the way down stops at 100%, so a second press is what lowers the volume itself.
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val code = event.keyCode
        if (code != KeyEvent.KEYCODE_VOLUME_UP && code != KeyEvent.KEYCODE_VOLUME_DOWN) {
            return super.dispatchKeyEvent(event)
        }
        val up = code == KeyEvent.KEYCODE_VOLUME_UP
        when (event.action) {
            KeyEvent.ACTION_DOWN -> {
                if (event.repeatCount == 0) {
                    taken = if (playerOpen && channel != null && (if (up) atTop() else boosted)) code else null
                }
                if (taken == code) {
                    if (event.repeatCount % 5 == 0 && (up || boosted)) channel?.invokeMethod("volumeKey", up)
                    return true
                }
            }
            KeyEvent.ACTION_UP -> if (taken == code) {
                taken = null
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }

    // While a film plays, Wi-Fi stays out of power saving, which otherwise slows it mid-film.
    // Android 10 and later take the low-latency lock (the high-performance one does nothing from
    // Android 14); it holds while Watcher is on screen, as it is while a film plays.
    private var wifiLock: WifiManager.WifiLock? = null

    private fun holdWifi(on: Boolean) {
        try {
            if (on) {
                if (wifiLock?.isHeld == true) return
                @Suppress("DEPRECATION")
                val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                else WifiManager.WIFI_MODE_FULL_HIGH_PERF
                wifiLock = (applicationContext.getSystemService(WIFI_SERVICE) as WifiManager)
                    .createWifiLock(mode, "watcher:playing")
                    .apply { setReferenceCounted(false); acquire() }
            } else {
                wifiLock?.let { if (it.isHeld) it.release() }
                wifiLock = null
            }
        } catch (e: Exception) {
            // A phone that refuses the lock plays as before.
        }
    }

    private fun atTop(): Boolean {
        val audio = getSystemService(AUDIO_SERVICE) as AudioManager
        return !audio.isStreamMute(AudioManager.STREAM_MUSIC) &&
            audio.getStreamVolume(AudioManager.STREAM_MUSIC) >=
            audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
    }

    // Android's answer to an install: when it needs the viewer to confirm, its screen opens.
    // Anything else but success (refused, failed) is told to Dart, which says so instead of
    // "installing" for ever. Success needs no word: the new app replaces this one.
    // On a cold start Dart isn't listening yet, so the answer waits until it says "ready".
    private fun installStatus(intent: Intent?) {
        if (intent?.action != INSTALL_STATUS) return
        val expected = getSharedPreferences(PREFS, MODE_PRIVATE).getString("installToken", null)
        if (expected == null || intent.getStringExtra(INSTALL_TOKEN) != expected) return
        val session = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        if (!answered.add("$session:$status")) return
        when (status) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                val confirm: Intent? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_INTENT)
                }
                systemInstaller(confirm)?.let { startActivity(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
            }
            PackageInstaller.STATUS_SUCCESS -> {}
            else -> {
                val said = mapOf(
                    "status" to status,
                    "message" to (intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: ""),
                )
                val dart = installs
                if (listening && dart != null) dart.invokeMethod("installStatus", said)
                else pendingStatus = said
            }
        }
    }

    // The screen to confirm an install is opened only if it belongs to the system's own package
    // installer, fixed to that one screen, and without any right to read or write files.
    private fun systemInstaller(confirm: Intent?): Intent? {
        confirm ?: return null
        val target = confirm.resolveActivity(packageManager) ?: return null
        val system = try {
            val info = packageManager.getApplicationInfo(target.packageName, 0)
            info.flags and ApplicationInfo.FLAG_SYSTEM != 0
        } catch (e: PackageManager.NameNotFoundException) {
            false
        }
        if (!system) return null
        confirm.component = target
        confirm.removeFlags(
            Intent.FLAG_GRANT_READ_URI_PERMISSION or
                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
        )
        return confirm
    }

    companion object {
        // Install answers already dealt with, by session and status, so none is acted on twice.
        private val answered = HashSet<String>()
        // A failed install's answer that came before Dart was listening.
        private var pendingStatus: Map<String, Any>? = null
    }

    // Per codec, the tallest picture the phone's hardware decodes at film speed, and the tallest
    // in ten-bit colour (0 when none takes it). Software decoders are left out: they can't keep up with a sharp copy.
    private fun decoders(): Map<String, Map<String, Any>> {
        val names = mapOf(
            "video/avc" to "H.264",
            "video/hevc" to "HEVC",
            "video/av01" to "AV1",
            "video/x-vnd.on2.vp9" to "VP9",
        )
        val tenBit = mapOf(
            "video/avc" to setOf(CodecProfileLevel.AVCProfileHigh10),
            "video/hevc" to setOf(
                CodecProfileLevel.HEVCProfileMain10,
                CodecProfileLevel.HEVCProfileMain10HDR10,
                CodecProfileLevel.HEVCProfileMain10HDR10Plus,
            ),
            "video/av01" to setOf(
                CodecProfileLevel.AV1ProfileMain10,
                CodecProfileLevel.AV1ProfileMain10HDR10,
                CodecProfileLevel.AV1ProfileMain10HDR10Plus,
            ),
            "video/x-vnd.on2.vp9" to setOf(
                CodecProfileLevel.VP9Profile2,
                CodecProfileLevel.VP9Profile2HDR,
                CodecProfileLevel.VP9Profile2HDR10Plus,
            ),
        )
        val sizes = listOf(3840 to 2160, 2560 to 1440, 1920 to 1080, 1280 to 720)
        val found = mutableMapOf<String, Map<String, Any>>()
        for (info in MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos) {
            if (info.isEncoder) continue
            val hardware = if (Build.VERSION.SDK_INT >= 29) {
                info.isHardwareAccelerated && !info.isSoftwareOnly
            } else {
                val n = info.name.lowercase()
                !n.startsWith("omx.google.") && !n.startsWith("c2.android.")
            }
            if (!hardware) continue
            for (mime in info.supportedTypes) {
                val codec = names[mime.lowercase()] ?: continue
                val caps = try {
                    info.getCapabilitiesForType(mime)
                } catch (e: Exception) {
                    continue
                }
                val video = caps.videoCapabilities ?: continue
                val height = sizes.firstOrNull { (w, h) ->
                    try {
                        video.areSizeAndRateSupported(w, h, 24.0)
                    } catch (e: Exception) {
                        false
                    }
                }?.second ?: continue
                val ten = caps.profileLevels.any { it.profile in (tenBit[mime.lowercase()] ?: emptySet()) }
                // Ten-bit is counted only at the size of a decoder that takes it.
                val before = found[codec]
                found[codec] = mapOf(
                    "height" to maxOf(height, (before?.get("height") as Int?) ?: 0),
                    "tenBitHeight" to maxOf(if (ten) height else 0, (before?.get("tenBitHeight") as Int?) ?: 0),
                )
            }
        }
        return found
    }

    private fun model(): String {
        val maker = Build.MANUFACTURER ?: ""
        val name = Build.MODEL ?: ""
        val label = if (name.startsWith(maker, ignoreCase = true)) name else "$maker $name"
        return label.trim().ifEmpty { "Android" }
    }

    // A self-test build reads its WATCHER_ settings from the launch intent, as a desktop reads
    // them from the environment. Dart ignores them unless it was built for self-testing.
    private fun launchSettings(): Map<String, String> {
        val extras = intent?.extras ?: return emptyMap()
        val found = HashMap<String, String>()
        for (key in extras.keySet()) {
            if (key.startsWith("WATCHER_")) found[key] = extras.getString(key) ?: ""
        }
        return found
    }

    // Android takes 1:2.39 to 2.39:1.
    private fun ratio(w: Int, h: Int): Rational {
        if (w <= 0 || h <= 0) return Rational(16, 9)
        val r = w.toDouble() / h
        return when {
            r > 2.39 -> Rational(239, 100)
            r < 1 / 2.39 -> Rational(100, 239)
            else -> Rational(w, h)
        }
    }

    private fun pipParams(): PictureInPictureParams? {
        if (Build.VERSION.SDK_INT < 26) return null
        val b = PictureInPictureParams.Builder().setAspectRatio(pipRatio)
        if (Build.VERSION.SDK_INT >= 31) {
            b.setAutoEnterEnabled(autoPip)
            b.setSeamlessResizeEnabled(true)
        }
        return b.build()
    }

    private fun updatePip() {
        val params = pipParams() ?: return
        try {
            setPictureInPictureParams(params)
        } catch (e: Exception) {
            // Picture in picture is turned off for this app or device.
        }
    }

    private fun enterPip(): Boolean {
        val params = pipParams() ?: return false
        if (!packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) return false
        return try {
            enterPictureInPictureMode(params)
        } catch (e: Exception) {
            false
        }
    }

    // Before Android 12 there's no automatic entry, so leaving the app during a film starts it.
    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (autoPip && Build.VERSION.SDK_INT in 26..30) enterPip()
    }

    override fun onPictureInPictureModeChanged(inPip: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(inPip, newConfig)
        channel?.invokeMethod("pip", inPip)
    }

    private fun brightness(): Double {
        val own = window.attributes.screenBrightness
        if (own >= 0) return own.toDouble()
        return try {
            Settings.System.getInt(contentResolver, Settings.System.SCREEN_BRIGHTNESS) / 255.0
        } catch (e: Exception) {
            0.5
        }
    }

    private fun onWifi(): Boolean {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return false
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return false
        return wifiLike(caps)
    }

    private fun wifiLike(caps: NetworkCapabilities) =
        caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)

    private fun watchNetwork() {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(n: Network, caps: NetworkCapabilities) {
                val wifi = wifiLike(caps)
                main.post { channel?.invokeMethod("network", wifi) }
            }

            override fun onLost(n: Network) {
                main.post { channel?.invokeMethod("network", onWifi()) }
            }
        }
        try {
            cm.registerDefaultNetworkCallback(callback)
            network = callback
        } catch (e: Exception) {
            // Without the callback, Dart asks once at the start.
        }
    }
}
