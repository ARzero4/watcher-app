package dev.abhiman.watcher

import android.Manifest
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.media.AudioManager
import android.media.MediaScannerConnection
import android.media.MediaCodecInfo.CodecProfileLevel
import android.media.MediaCodecList
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.StatFs
import android.os.storage.StorageManager
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Rational
import android.view.KeyEvent
import android.view.MotionEvent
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

// Answers from the folder picker and the storage access question.
private const val CHOOSE_FOLDER = 51
private const val ASK_STORAGE = 52
private const val ASK_NOTIFICATIONS = 41

// What Dart can't reach on its own: the device's ID, picture in picture, screen brightness, the
// media volume and its buttons, links, the connection type and Data Saver, the downloads
// notification, video files other apps open Watcher with, whether the screen shows HDR, and
// installing updates, and a folder of the phone's own for downloads.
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
    private var media: MediaControls? = null
    // Game controllers: the right stick (Pads.kt).
    private var pads: Pads? = null
    // Whether Dart has said it's listening for install answers on this engine.
    private var listening = false
    private var autoPip = false
    private var pipRatio = Rational(16, 9)
    private var network: ConnectivityManager.NetworkCallback? = null
    // Whether Dart has asked for a tap on the downloads notification, so later taps can be sent
    // straight to it, and a tap that came before that.
    private var askedDownloads = false
    private var downloadsWaiting = false
    // Resume pressed on the "paused" notification, before Dart could take it (it started the app).
    private var resumeWaiting = false
    // Likewise for a title tapped in the TV's Continue watching row: its place in Watcher.
    private var askedPlace = false
    private var placeWaiting: String? = null
    // Told by the player: whether it's open, and whether it takes every press of the volume
    // buttons ("boosted": the player steps its own volume first, the phone's past its ends).
    private var playerOpen = false
    private var boosted = false
    // The volume button whose press went to the player, so its repeats and release do too.
    private var taken: Int? = null
    private val main = Handler(Looper.getMainLooper())
    // Video files other apps opened Watcher with, by Watcher's own number for each, kept open
    // while the player reads them (openFile). Whether Dart has asked for one yet, and one that
    // came before that.
    private val files = HashMap<Int, ParcelFileDescriptor>()
    private var nextFile = 1
    private var askedFiles = false
    private var fileWaiting: Map<String, Any>? = null
    // Hears Data Saver turned on or off for Watcher while it's open.
    private var saverWatch: BroadcastReceiver? = null
    // Hears the downloads notification's Pause all, for Dart.
    private var downloadButtons: BroadcastReceiver? = null
    // A folder being chosen for downloads, and storage access being asked for: each answered when
    // the picker, the settings page or the permission question comes back.
    private var choosing: MethodChannel.Result? = null
    private var asking: MethodChannel.Result? = null
    // Android's notifications question, answered in onRequestPermissionsResult.
    private var askingNotes: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        media = MediaControls(this, flutterEngine.dartExecutor.binaryMessenger)
        pads = Pads(flutterEngine.dartExecutor.binaryMessenger)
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
                // The whole screen's shorter side in dp, which split screen and picture in
                // picture don't shrink, as they do the window's.
                "deviceSmallestWidth" -> result.success(deviceSmallestWidth())
                // A TV: its own layout, the remote's keys, and the TV's own volume.
                "isTv" -> result.success(isTv())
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
                "installApk" -> installApk(call.argument<String>("path") ?: "", result)
                // The kind of processor this device's system runs on first (arm64-v8a,
                // armeabi-v7a, x86_64), so an update fetches the APK built for it alone.
                "primaryAbi" -> result.success(Build.SUPPORTED_ABIS.firstOrNull())
                // Whether anything here opens a web link (a trailer's): a TV may have no browser
                // or YouTube app at all.
                "linksOpen" -> result.success(
                    try {
                        Intent(Intent.ACTION_VIEW, Uri.parse("https://www.youtube.com/watch?v=0"))
                            .resolveActivity(packageManager) != null
                    } catch (e: Exception) {
                        true
                    }
                )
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
                // [network]: the film comes over the network, so Wi-Fi is kept quick too. A
                // downloaded one only keeps the screen on.
                "keepScreenOn" -> {
                    if (call.argument<Boolean>("on") == true) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        holdWifi(call.argument<Boolean>("network") != false)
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
                // And Resume pressed on the "paused" notification, once the downloads are up.
                "resumeAsked" -> {
                    result.success(resumeWaiting)
                    resumeWaiting = false
                }
                // Likewise for a video file another app started Watcher with.
                // And for a title opened from the TV's Continue watching row.
                "placeAsked" -> {
                    askedPlace = true
                    result.success(placeWaiting)
                    placeWaiting = null
                }
                // Android TV's Continue watching row, as Watcher's own is now.
                "watchNext" -> {
                    @Suppress("UNCHECKED_CAST")
                    val entries = (call.argument<List<Any?>>("entries") ?: emptyList())
                        .filterIsInstance<Map<String, Any?>>()
                    WatchNext.publish(this, entries)
                    result.success(null)
                }
                "openedFile" -> {
                    askedFiles = true
                    result.success(fileWaiting)
                    fileWaiting = null
                }
                // The player is done with an opened file.
                "closeFile" -> {
                    call.argument<Int>("id")?.let { closeFile(it) }
                    result.success(null)
                }
                "hdrScreen" -> result.success(hdrScreen())
                // A TV's screen at a refresh rate the film's frames fit, and back.
                "matchFrameRate" -> result.success(matchFrameRate(call.argument<Double>("fps") ?: 0.0))
                "clearFrameRate" -> {
                    clearFrameRate()
                    result.success(null)
                }
                // A folder for downloads, from Android's own folder picker: its path, "" for one
                // that isn't on the phone or its SD card (a cloud's), or null when none was chosen.
                // Before Android 11 an SD card can be written only in Watcher's own folder there,
                // so a folder on one comes back as that folder, marked "card:".
                "chooseFolder" -> {
                    choosing?.success(null)
                    choosing = result
                    try {
                        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), CHOOSE_FOLDER)
                    } catch (e: ActivityNotFoundException) {
                        choosing = null
                        result.success(null)
                    }
                }
                // Access to write outside Watcher's own storage: the storage permission before
                // Android 11, "All files access" from then on. True once it's held.
                "askStorage" -> askStorage(result)
                // A finished download, shown in gallery and file apps.
                "scanFile" -> {
                    call.argument<String>("path")?.let {
                        MediaScannerConnection.scanFile(this, arrayOf(it), null, null)
                    }
                    result.success(null)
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
                "networkInfo" -> result.success(networkInfo())
                // Whether Watcher's notifications show ("on"), and whether Android would ask for
                // them (Android 13 on, not granted yet).
                "notifications" -> result.success(
                    mapOf("on" to notificationsOn(), "canAsk" to canAskNotifications()),
                )
                // Android's own question, asked only after Watcher has said why (lib/android/
                // notify_ask.dart): "granted", "denied", or "blocked" when Android won't ask again.
                "askNotifications" -> {
                    if (!canAskNotifications()) {
                        result.success(if (notificationsOn()) "granted" else "blocked")
                    } else {
                        askingNotes?.success(notesAnswer())
                        askingNotes = result
                        requestPermissions(
                            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                            ASK_NOTIFICATIONS,
                        )
                    }
                }
                // Watcher's page in Android's notification settings (Settings shows the way there
                // while they're off).
                "notificationSettings" -> result.success(openNotificationSettings())
                "downloads" -> {
                    DownloadService.show(
                        this,
                        call.argument<Boolean>("active") == true,
                        call.argument<String>("title") ?: "",
                        call.argument<String>("text") ?: "",
                        call.argument<Int>("progress") ?: -1,
                        call.argument<Boolean>("busy") != false,
                        call.argument<Boolean>("idle") == true,
                        call.argument<Boolean>("wifiOnly") == true,
                        call.argument<Boolean>("pause") == true,
                    )
                    // Everything paused from the notification: it stays, with Resume.
                    if (call.argument<Boolean>("paused") == true) {
                        DownloadService.paused(
                            this,
                            call.argument<String>("title") ?: "",
                            call.argument<String>("text") ?: "",
                        )
                    }
                    result.success(null)
                }
                // A download finished while Watcher was away from the screen.
                "downloadDone" -> {
                    DownloadService.finished(
                        this,
                        call.argument<String>("key") ?: "",
                        call.argument<String>("title") ?: "",
                        call.argument<String>("place") ?: "",
                    )
                    result.success(null)
                }
                // New episodes of followed series: looked for daily while Watcher runs in the
                // background (EpisodeJob), and told here when found.
                "watchEpisodes" -> {
                    EpisodeJob.schedule(this)
                    result.success(null)
                }
                // Alerts turned off, or signed out: no daily look.
                "stopEpisodes" -> {
                    EpisodeJob.cancel(this)
                    result.success(null)
                }
                "newEpisodes" -> {
                    EpisodeJob.show(
                        this,
                        call.argument<String>("title") ?: "",
                        call.argument<String>("text") ?: "",
                        call.argument<String>("place") ?: "",
                    )
                    result.success(null)
                }
                // The bytes free where a download is saved, so one that can't fit isn't started.
                "freeSpace" -> result.success(
                    try {
                        StatFs(call.argument<String>("path") ?: "").availableBytes
                    } catch (e: Exception) {
                        null
                    }
                )
                else -> result.notImplemented()
            }
        }
        watchNetwork()
        hearDownloadButtons()
        // The daily look for new episodes asks Dart, which says when it's done.
        EpisodeJob.look = { done ->
            val dart = channel
            if (dart == null) done()
            else dart.invokeMethod("checkEpisodes", null, object : MethodChannel.Result {
                override fun success(result: Any?) = done()
                override fun error(code: String, message: String?, details: Any?) = done()
                override fun notImplemented() = done()
            })
        }
        // The downloads' job, started by Android once its network is there, has Dart look at the
        // network again, so the queue moves at once.
        if (Build.VERSION.SDK_INT >= 34) {
            DownloadJob.dartRunning = true
            DownloadJob.started = {
                channel?.invokeMethod("network", onWifi())
                channel?.invokeMethod("networkInfo", networkInfo())
            }
        }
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
        saverWatch?.let {
            try {
                unregisterReceiver(it)
            } catch (e: Exception) {
                // Already gone.
            }
        }
        saverWatch = null
        downloadButtons?.let {
            try {
                unregisterReceiver(it)
            } catch (e: Exception) {
                // Already gone.
            }
        }
        downloadButtons = null
        EpisodeJob.look = null
        hearScreenOff(false)
        // The player went with Dart: its files are let go.
        for (id in files.keys.toList()) closeFile(id)
        fileWaiting = null
        askedFiles = false
        media?.clear()
        media = null
        channel = null
        installs = null
        listening = false
        askedDownloads = false
        askedPlace = false
        playerOpen = false
        boosted = false
        // Closing for good takes Dart, and the downloads in it, with it: the notification and
        // its locks go too, rather than staying frozen.
        if (isFinishing) DownloadService.show(this, false, "", "", -1, false)
        if (Build.VERSION.SDK_INT >= 34) {
            DownloadJob.dartRunning = false
            DownloadJob.started = null
        }
        super.onDestroy()
    }

    // Hands a downloaded update to Android's installer, at the viewer's tap on Install. The first
    // time, Android asks to allow installs from Watcher, and to confirm the update. From Android
    // 12, once Watcher has installed itself, the tap is all an update takes: Android doesn't ask
    // again (copyToInstaller). Before that, it asks to confirm each one. The update (tens of
    // megabytes) is copied to the installer off the main thread, which would otherwise hold the
    // screen still meanwhile.
    private fun installApk(path: String, result: MethodChannel.Result) {
        val file = java.io.File(path)
        if (!file.isFile) return result.success("missing")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
            // Some TVs have no such screen, or only the general one: the viewer is told where to
            // allow it by hand ("permission-manual").
            val shown = listOf(
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")),
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES),
            ).any { opened(it) }
            return result.success(if (shown) "permission" else "permission-manual")
        }
        Thread {
            val said = copyToInstaller(file)
            main.post { result.success(said) }
        }.start()
    }

    private fun opened(intent: Intent): Boolean = try {
        startActivity(intent)
        true
    } catch (e: ActivityNotFoundException) {
        false
    } catch (e: SecurityException) {
        false
    }

    private fun copyToInstaller(file: java.io.File): String {
        val installer = packageManager.packageInstaller
        var created: Int? = null
        return try {
            val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
            params.setAppPackageName(packageName)
            // Started only by the viewer's tap on Install. From Android 12 that tap is enough when
            // Watcher installed the version being replaced (the manifest holds the right to it);
            // otherwise, the first time, Android still shows its screen to confirm. Either way the
            // answer is checked as before (installStatus: its token, and the system's installer).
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
        if (savedInstanceState == null && !again) heard(intent)
        if (isTv()) WatchNext.dropOldRow(this)
        dropOldChannels()
    }

    // What an intent asks of Watcher. Before Android 13, an intent from another app carrying
    // something this app can't unpack throws as its extras are first read: such an intent is
    // ignored rather than closing Watcher.
    private fun heard(intent: Intent?) {
        for (take in listOf(::installStatus, ::openDownloads, ::openPlace, ::openFile)) {
            try {
                take(intent)
            } catch (e: RuntimeException) {
                // Extras that can't be read: nothing is asked.
            }
        }
    }

    // Notification channels of features since removed, deleted once so they don't stay in
    // Android's settings: "Played from your other devices" (play_on), the remote control's.
    private fun dropOldChannels() {
        if (Build.VERSION.SDK_INT < 26) return
        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        if (prefs.getBoolean("playOnChannelGone", false)) return
        try {
            (getSystemService(NOTIFICATION_SERVICE) as NotificationManager).deleteNotificationChannel("play_on")
            prefs.edit().putBoolean("playOnChannelGone", true).apply()
        } catch (e: Exception) {
            // Tried again at the next start.
        }
    }

    private fun isTv(): Boolean =
        (getSystemService(UI_MODE_SERVICE) as android.app.UiModeManager)
            .currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
            packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)

    // Flutter's last page popped (SystemNavigator.pop, as back on a screen with nothing behind
    // it does, the start and sign-in screens included) leaves Watcher in the background, as
    // back on Home does ("toBack"), rather than ending the activity: downloads running in Dart
    // carry on, and coming back finds Watcher as it was.
    override fun popSystemNavigator(): Boolean = moveTaskToBack(true)

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        heard(intent)
    }

    // Data Saver may have been turned on or off while Watcher was away, and Wi-Fi come or gone
    // while Android held the app still.
    override fun onResume() {
        super.onResume()
        channel?.invokeMethod("network", onWifi())
        channel?.invokeMethod("networkInfo", networkInfo())
    }

    // A video file another app opened Watcher with ("Open with Watcher" in a file manager, the
    // VIEW filter in the manifest). Watcher may read it only through Android, so it's opened
    // here, and the player reads it as fd://N, a file descriptor libmpv reads directly. It stays
    // open, held here, until the player says it's done ("closeFile"): the player may open the
    // film again mid-way (after a hiccup), so libmpv mustn't close it after the first time, as
    // fdclose:// would. Dart gets its number, its name and size; on a cold start it waits until
    // Dart asks ("openedFile"). A file Android won't hand over is said by name, so Dart can say
    // it couldn't be opened.
    private fun openFile(intent: Intent?) {
        if (intent?.action != Intent.ACTION_VIEW) return
        val uri = intent.data ?: return
        if (uri.scheme != ContentResolver.SCHEME_CONTENT && uri.scheme != ContentResolver.SCHEME_FILE) {
            return
        }
        var name = uri.lastPathSegment?.substringAfterLast('/') ?: ""
        var size = -1L
        if (uri.scheme == ContentResolver.SCHEME_CONTENT) {
            try {
                contentResolver.query(
                    uri,
                    arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                    null,
                    null,
                    null,
                )?.use { row ->
                    if (row.moveToFirst()) {
                        val n = row.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (n >= 0 && !row.isNull(n)) name = row.getString(n)
                        val s = row.getColumnIndex(OpenableColumns.SIZE)
                        if (s >= 0 && !row.isNull(s)) size = row.getLong(s)
                    }
                }
            } catch (e: Exception) {
                // Named by its address instead.
            }
        }
        if (name.isBlank()) name = "Video"
        val said: Map<String, Any> = try {
            val held = contentResolver.openFileDescriptor(uri, "r")
                ?: throw java.io.FileNotFoundException()
            // A pipe (a file still arriving from the cloud) has no size; it plays, without skips.
            if (size <= 0) size = held.statSize
            val id = nextFile++
            files[id] = held
            mapOf("id" to id, "url" to "fd://${held.fd}", "name" to name, "size" to size)
        } catch (e: Exception) {
            mapOf("failed" to true, "name" to name)
        }
        val dart = channel
        if (askedFiles && dart != null) {
            dart.invokeMethod("openFile", said)
        } else {
            // Only the newest waits; one opened before it is let go.
            (fileWaiting?.get("id") as? Int)?.let { closeFile(it) }
            fileWaiting = said
        }
    }

    private fun closeFile(id: Int) {
        try {
            files.remove(id)?.close()
        } catch (e: Exception) {
            // Already closed.
        }
    }

    // Whether this screen shows HDR (Android 8 and later): it says it takes some kind of HDR. On
    // Android 14 and later the mode it's in now is asked too (a TV lists its HDR kinds there),
    // and whether it can show HDR brighter than ordinary white. Before Android 8, no.
    private fun hdrScreen(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        return try {
            val shown = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                display
            } else {
                @Suppress("DEPRECATION")
                windowManager.defaultDisplay
            } ?: return false
            if (Build.VERSION.SDK_INT >= 34) {
                shown.mode.supportedHdrTypes.isNotEmpty() ||
                    shown.isHdrSdrRatioAvailable ||
                    shown.isHdr
            } else {
                shown.isHdr
            }
        } catch (e: Exception) {
            false
        }
    }

    // Whether Watcher asked the screen for a mode of its own, for a film's frame rate.
    private var modeAsked = false

    // The screen switched to a refresh rate the film's frames divide into evenly (24 Hz for a
    // film at 24 frames a second, 50 for 25), so no frame shows longer than the others and pans
    // don't judder: a TV's lowest such rate, a phone or tablet's highest (120 Hz for 24 fps
    // rather than 48), so the controls over the film stay smooth. Only as the TV's own setting for matching the content's frame rate allows
    // (Android 12 on): never, only where the switch is seamless, or always. A screen already at a
    // rate that fits (120 Hz for 24) is left as it is, without the moment of black a switch
    // costs. Only the refresh rate changes, never the resolution. True when the screen fits the
    // film now, or will once it has switched.
    private fun matchFrameRate(fps: Double): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || !fps.isFinite() || fps < 10 || fps > 144) {
            return false
        }
        return try {
            val shown = display ?: return false
            val now = shown.mode
            var seamlessOnly = false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val displays = getSystemService(android.hardware.display.DisplayManager::class.java)
                when (displays.matchContentFrameRateUserPreference) {
                    android.hardware.display.DisplayManager.MATCH_CONTENT_FRAMERATE_NEVER -> return false
                    android.hardware.display.DisplayManager.MATCH_CONTENT_FRAMERATE_SEAMLESSS_ONLY ->
                        seamlessOnly = true
                }
            }
            if (fits(now.refreshRate, fps)) return true
            val seamless = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                now.alternativeRefreshRates
            } else {
                FloatArray(0)
            }
            val best = shown.supportedModes
                .filter {
                    it.physicalWidth == now.physicalWidth &&
                        it.physicalHeight == now.physicalHeight &&
                        fits(it.refreshRate, fps) &&
                        (!seamlessOnly || seamless.any { r -> kotlin.math.abs(r - it.refreshRate) < 0.01f })
                }
                // The closest fit (23.976 Hz before 24 for a film at 23.976), then the lowest rate
                // on a TV, the highest on a phone.
                .minWithOrNull(
                    compareBy({ miss(it.refreshRate, fps) }, { if (isTv()) it.refreshRate else -it.refreshRate }),
                )
                ?: return false
            val attributes = window.attributes
            attributes.preferredDisplayModeId = best.modeId
            attributes.preferredRefreshRate = best.refreshRate
            window.attributes = attributes
            modeAsked = true
            true
        } catch (e: Exception) {
            false
        }
    }

    // How far a refresh rate is from showing each frame a whole number of times.
    private fun miss(rate: Float, fps: Double): Double {
        val times = rate / fps
        return kotlin.math.abs(times - kotlin.math.round(times))
    }

    private fun fits(rate: Float, fps: Double) = rate / fps >= 0.99 && miss(rate, fps) < 0.002

    // Once the player closes: the screen back at the mode the system chooses. The app never asks
    // for a rate of its own outside a film: held at a phone's fastest (120 Hz), Home's moving
    // shelves had twice the frames to draw and the phone dropped them, the cards jumping.
    private fun clearFrameRate() {
        if (!modeAsked) return
        modeAsked = false
        try {
            val attributes = window.attributes
            attributes.preferredDisplayModeId = 0
            attributes.preferredRefreshRate = 0f
            window.attributes = attributes
        } catch (e: Exception) {
            // The window has gone with the activity.
        }
    }

    // A tap on the downloads notification opens Downloads. On a cold start Dart isn't listening
    // yet, so it waits until Dart asks. Resume on the "paused" notification opens it too, and
    // resumes them: it works after Android has closed the app, when only a new start can. Only
    // Watcher's own (with the seal, as WatchNext's taps carry) resumes anything.
    private fun openDownloads(intent: Intent?) {
        if (intent?.getBooleanExtra(DownloadService.OPEN_DOWNLOADS, false) != true) return
        intent.removeExtra(DownloadService.OPEN_DOWNLOADS)
        val resume = intent.getStringExtra(DownloadService.RESUME_ALL)
            ?.also { intent.removeExtra(DownloadService.RESUME_ALL) } == WatchNext.seal(this)
        val dart = channel
        if (askedDownloads && dart != null) {
            dart.invokeMethod("openDownloads", null)
            if (resume) dart.invokeMethod("downloadsButton", "resume")
        } else {
            downloadsWaiting = true
            if (resume) resumeWaiting = true
        }
    }

    // A title tapped in the TV's Continue watching row (WatchNext) opens where it was left. On a
    // cold start Dart isn't listening yet, so it waits until Dart asks. Dart checks the place is
    // one of its own before going there, as any app could send this.
    // A player asked for by another app (no seal: WatchNext.sealed) opens the title's page
    // instead, so a film never starts streaming, perhaps on mobile data, without the viewer.
    private fun openPlace(intent: Intent?) {
        val place = when (intent?.action) {
            WatchNext.OPEN_PLACE ->
                (intent.getStringExtra(WatchNext.PLACE)?.also { intent.removeExtra(WatchNext.PLACE) }
                    ?: intent.dataString)
                    ?.let { if (WatchNext.sealed(this, intent)) it else WatchNext.asTitlePage(it) }
                    ?.takeIf { it.isNotEmpty() }
            else -> null
        } ?: return
        val dart = channel
        if (askedPlace && dart != null) dart.invokeMethod("openPlace", place)
        else placeWaiting = place
    }

    // A controller's sticks: noted for Pads, then as always (Android turns the left stick into
    // D-pad keys).
    override fun dispatchGenericMotionEvent(ev: MotionEvent): Boolean {
        pads?.noteMotion(ev)
        return super.dispatchGenericMotionEvent(ev)
    }


    // While the player is open and asks for them ("boosted"), the volume buttons go to it, which
    // steps its own volume first and the phone's only past its ends (volume_boost.dart), in the
    // same order as its keys and swipes. Asked for less (an older player), up goes to it only
    // with the media volume already at its top. Otherwise they work as always. A held button
    // steps about four times a second.
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        pads?.noteKey(event)
        val code = event.keyCode
        if (code != KeyEvent.KEYCODE_VOLUME_UP && code != KeyEvent.KEYCODE_VOLUME_DOWN) {
            return super.dispatchKeyEvent(event)
        }
        val up = code == KeyEvent.KEYCODE_VOLUME_UP
        when (event.action) {
            KeyEvent.ACTION_DOWN -> {
                if (event.repeatCount == 0) {
                    taken = if (playerOpen && channel != null && (boosted || (up && atTop()))) code else null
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

    // While a film from the network plays, Wi-Fi stays out of power saving, which otherwise slows
    // it mid-film. Android 10 and later take the low-latency lock (the high-performance one does
    // nothing from Android 14); it holds while Watcher is on screen, as it is while a film plays.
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

    // The largest window the app could have on this screen now: the whole screen, or the half of
    // a foldable that's open, whatever size the window itself is.
    private fun deviceSmallestWidth(): Int {
        val pixels = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val whole = windowManager.maximumWindowMetrics.bounds
            minOf(whole.width(), whole.height())
        } else {
            val size = android.graphics.Point()
            @Suppress("DEPRECATION")
            windowManager.defaultDisplay.getRealSize(size)
            minOf(size.x, size.y)
        }
        return (pixels / resources.displayMetrics.density).roundToInt()
    }

    private fun model(): String {
        val maker = Build.MANUFACTURER ?: ""
        val name = Build.MODEL ?: ""
        val label = if (name.startsWith(maker, ignoreCase = true)) name else "$maker $name"
        return label.trim().ifEmpty { "Android" }
    }

    private fun hasStorage(): Boolean = if (Build.VERSION.SDK_INT >= 30) {
        Environment.isExternalStorageManager()
    } else {
        checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun askStorage(result: MethodChannel.Result) {
        if (hasStorage()) return result.success(true)
        asking?.success(hasStorage())
        asking = result
        if (Build.VERSION.SDK_INT < 30) {
            requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), ASK_STORAGE)
            return
        }
        // Watcher's own line in the list if the phone has it, else the whole list.
        val own = Intent(
            Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
            Uri.parse("package:$packageName"),
        )
        for (page in listOf(own, Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))) {
            try {
                startActivityForResult(page, ASK_STORAGE)
                return
            } catch (e: ActivityNotFoundException) {
                // The next.
            }
        }
        asking = null
        result.success(false)
    }

    // The path of a folder the picker chose: on the phone's own storage, an SD card, or the
    // picker's Downloads. Null for anything else (a cloud's folder).
    private fun folderPath(tree: Uri): String? {
        val id = try {
            DocumentsContract.getTreeDocumentId(tree)
        } catch (e: Exception) {
            return null
        }
        if (tree.authority == "com.android.providers.downloads.documents") {
            return if (id.startsWith("raw:")) id.removePrefix("raw:") else downloadsFolder(tree, id)
        }
        if (tree.authority != "com.android.externalstorage.documents") return null
        val volume = id.substringBefore(':')
        val rest = id.substringAfter(':', "").trim('/')
        val primary = volume.equals("primary", ignoreCase = true)
        val base = if (primary) Environment.getExternalStorageDirectory().path else volumeRoot(volume)
        val path = if (rest.isEmpty()) base else "$base/$rest"
        // Before Android 11 an app may write to an SD card only in its own folder there, whatever
        // access it's given: that folder instead, marked so Dart can say why.
        if (!primary && Build.VERSION.SDK_INT < 30) {
            val own = getExternalFilesDirs(null).filterNotNull()
                .firstOrNull { it.path.startsWith("$base/") } ?: return path
            if (path == own.path || path.startsWith("${own.path}/")) return path
            return "card:${own.path}/Watcher"
        }
        return path
    }

    // A folder the picker found through its Downloads, named by Android's number for it rather
    // than by its path. Android's media list says where it is, when Watcher may see that; else
    // it's taken by its name as a folder straight inside Downloads, where the picker shows them.
    // Downloads itself is "downloads". Null when it can't be told, rather than Downloads itself.
    private fun downloadsFolder(tree: Uri, id: String): String? {
        val downloads = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS).path
        if (id == "downloads") return downloads
        val number = id.substringAfter(':', "").toLongOrNull()
        if (number != null && Build.VERSION.SDK_INT >= 29) {
            try {
                contentResolver.query(
                    MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL),
                    arrayOf(MediaStore.MediaColumns.RELATIVE_PATH, MediaStore.MediaColumns.DISPLAY_NAME),
                    "${MediaStore.MediaColumns._ID} = ?",
                    arrayOf("$number"),
                    null,
                )?.use { row ->
                    if (row.moveToFirst()) {
                        val within = row.getString(0)?.trim('/')
                        val name = row.getString(1)
                        if (!within.isNullOrEmpty() && !name.isNullOrEmpty()) {
                            return "${Environment.getExternalStorageDirectory().path}/$within/$name"
                        }
                    }
                }
            } catch (e: Exception) {
                // Not Watcher's to see: by its name instead.
            }
        }
        val name = try {
            contentResolver.query(
                DocumentsContract.buildDocumentUriUsingTree(tree, id),
                arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { row -> if (row.moveToFirst()) row.getString(0) else null }
        } catch (e: Exception) {
            null
        }
        return if (name.isNullOrBlank() || name.contains('/')) null else "$downloads/$name"
    }

    // Where an SD card (or other storage) with this ID is.
    private fun volumeRoot(uuid: String): String {
        if (Build.VERSION.SDK_INT >= 30) {
            val storage = getSystemService(StorageManager::class.java)
            for (v in storage.storageVolumes) {
                if (v.uuid.equals(uuid, ignoreCase = true)) v.directory?.path?.let { return it }
            }
        }
        return "/storage/$uuid"
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            CHOOSE_FOLDER -> {
                val tree = if (resultCode == RESULT_OK) data?.data else null
                choosing?.success(tree?.let { folderPath(it) ?: "" })
                choosing = null
            }
            ASK_STORAGE -> {
                asking?.success(hasStorage())
                asking = null
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == ASK_STORAGE) {
            asking?.success(hasStorage())
            asking = null
        }
        if (requestCode == ASK_NOTIFICATIONS) {
            askingNotes?.success(notesAnswer())
            askingNotes = null
        }
    }

    // Notifications show: allowed, and not turned off in Android's settings.
    private fun notificationsOn(): Boolean =
        (getSystemService(NOTIFICATION_SERVICE) as android.app.NotificationManager)
            .areNotificationsEnabled()

    private fun canAskNotifications(): Boolean = Build.VERSION.SDK_INT >= 33 &&
        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
        PackageManager.PERMISSION_GRANTED

    // After Android's question: refused with no reason to give any more means Android won't show
    // it again (after two refusals).
    private fun notesAnswer(): String = when {
        Build.VERSION.SDK_INT < 33 -> if (notificationsOn()) "granted" else "blocked"
        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED -> "granted"
        shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS) -> "denied"
        else -> "blocked"
    }

    // Watcher's own notification settings (Android 8 on), else its app page.
    private fun openNotificationSettings(): Boolean {
        val pages = buildList {
            if (Build.VERSION.SDK_INT >= 26) {
                add(
                    Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, packageName),
                )
            }
            add(
                Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.parse("package:$packageName"),
                ),
            )
        }
        for (page in pages) {
            try {
                startActivity(page)
                return true
            } catch (e: ActivityNotFoundException) {
                // The next.
            }
        }
        return false
    }

    // A self-test build reads its WATCHER_ settings from the launch intent, as a desktop reads
    // them from the environment. Dart ignores them unless it was built for self-testing.
    private fun launchSettings(): Map<String, String> {
        val found = HashMap<String, String>()
        try {
            val extras = intent?.extras ?: return found
            for (key in extras.keySet()) {
                if (key.startsWith("WATCHER_")) found[key] = extras.getString(key) ?: ""
            }
        } catch (e: RuntimeException) {
            // Extras that can't be read: none.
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
        hearScreenOff(inPip)
    }

    // A phone locked, or its screen turned off, with the film in its small window: the film is
    // paused, as the lock screen's own Pause would, unless the viewer chose to keep its sound
    // playing (MediaControls). Heard as the screen goes off, and checked again as Android stops
    // the activity, which it does as the phone locks.
    private var screenOff: BroadcastReceiver? = null

    private fun hearScreenOff(inPip: Boolean) {
        if (inPip && screenOff == null) {
            val heard = object : BroadcastReceiver() {
                override fun onReceive(context: Context, intent: Intent) {
                    if (intent.action == Intent.ACTION_SCREEN_OFF) pauseIfLocked()
                }
            }
            try {
                val filter = IntentFilter(Intent.ACTION_SCREEN_OFF)
                if (Build.VERSION.SDK_INT >= 33) {
                    registerReceiver(heard, filter, Context.RECEIVER_NOT_EXPORTED)
                } else {
                    registerReceiver(heard, filter)
                }
                screenOff = heard
            } catch (e: Exception) {
                // Checked in onStop alone.
            }
        } else if (!inPip) {
            screenOff?.let {
                try {
                    unregisterReceiver(it)
                } catch (e: Exception) {
                    // Already gone.
                }
            }
            screenOff = null
        }
    }

    private fun pauseIfLocked() {
        if (Build.VERSION.SDK_INT < 26 || !isInPictureInPictureMode || isTv()) return
        val power = getSystemService(POWER_SERVICE) as android.os.PowerManager
        val keyguard = getSystemService(KEYGUARD_SERVICE) as android.app.KeyguardManager
        if (power.isInteractive && !keyguard.isKeyguardLocked) return
        media?.pauseUnlessKept()
    }

    override fun onStop() {
        super.onStop()
        pauseIfLocked()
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
        return wifiNow(cm, caps)
    }

    // Wi-Fi as far as downloads are concerned. A VPN that says it's metered (VPN apps do by
    // default from Android 10) would otherwise hide the Wi-Fi it runs over, and "Only on Wi-Fi"
    // would wait for ever: the network under it is looked at instead.
    private fun wifiNow(cm: ConnectivityManager, caps: NetworkCapabilities): Boolean =
        wifiLike(caps) || (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) && underVpn(cm) == true)

    // Under a VPN: true when it runs over Wi-Fi or a cable that isn't metered, false over mobile
    // data (or a metered Wi-Fi), and null when Android shows no network under it.
    private fun underVpn(cm: ConnectivityManager): Boolean? = try {
        @Suppress("DEPRECATION")
        val under = cm.allNetworks.mapNotNull { cm.getNetworkCapabilities(it) }.filter {
            !it.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
                it.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        }
        if (under.any { wifiLike(it) }) true else if (under.isNotEmpty()) false else null
    } catch (e: Exception) {
        null
    }

    // What the player weighs about the connection: whether Android counts it as metered (its
    // transport is a poor guide to that), whether Data Saver is on for Watcher there, Android's
    // own estimate of the speed down, and a short name for this network that keeps its speed
    // apart from other networks'. Wi-Fi's own name needs the location permission, so the name is
    // a hash of its gateways, name servers and domain instead; mobile data is one network.
    private fun networkInfo(): Map<String, Any> {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return emptyMap()
        val n = cm.activeNetwork
            ?: return mapOf("key" to "none", "metered" to false, "dataSaver" to false)
        val caps = cm.getNetworkCapabilities(n) ?: return emptyMap()
        return networkInfo(cm, n, caps)
    }

    private fun networkInfo(
        cm: ConnectivityManager,
        n: Network,
        caps: NetworkCapabilities,
    ): Map<String, Any> {
        val free = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) ||
            (Build.VERSION.SDK_INT >= 30 &&
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_TEMPORARILY_NOT_METERED))
        val kind = when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "wired"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "mobile"
            else -> "other"
        }
        val key = if (kind == "mobile") kind else try {
            val link = cm.getLinkProperties(n)
            val gateways = link?.routes.orEmpty()
                .mapNotNull { it.gateway?.hostAddress }
                .filter { it != "0.0.0.0" && it != "::" }
                .sorted()
            val servers = link?.dnsServers.orEmpty().mapNotNull { it.hostAddress }.sorted()
            val seen = listOf(gateways.joinToString(","), servers.joinToString(","), link?.domains ?: "")
            "$kind:${Integer.toHexString(seen.joinToString("|").hashCode())}"
        } catch (e: Exception) {
            kind
        }
        return mapOf(
            "key" to key,
            "metered" to !free,
            "dataSaver" to (!free && dataSaverOn(cm)),
            "down" to caps.linkDownstreamBandwidthKbps,
            // A metered VPN over a network Android doesn't show: downloads waiting for Wi-Fi
            // say the VPN is why.
            "vpnMetered" to (!free && caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
                underVpn(cm) == null),
        )
    }

    // Android's Data Saver (Android 7 and later), on for Watcher: on, and Watcher isn't one of
    // the apps let through it. It only counts on a metered network.
    private fun dataSaverOn(cm: ConnectivityManager): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
            cm.restrictBackgroundStatus == ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED

    // Wi-Fi or a cable, and not metered: another phone's hotspot is Wi-Fi to this one, but its
    // data is that phone's mobile data, and Android says so by counting it as metered.
    private fun wifiLike(caps: NetworkCapabilities) =
        (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) &&
            (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) ||
                (Build.VERSION.SDK_INT >= 30 &&
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_TEMPORARILY_NOT_METERED)))

    // The downloads notification's Pause all. Registered while Dart runs, as the downloads are
    // in Dart; a press without the token this run of the app made isn't Watcher's own. (Resume,
    // on the notification that outlives the app, opens it instead: openDownloads.)
    private fun hearDownloadButtons() {
        val heard = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                // Before Android 13 any app can reach this, and extras it can't read would throw.
                val said = try {
                    intent.getStringExtra(DownloadService.TOKEN)
                } catch (e: Exception) {
                    null
                }
                if (said != DownloadService.token) return
                if (intent.action != DownloadService.PAUSE_ALL) return
                channel?.invokeMethod("downloadsButton", "pause")
            }
        }
        val filter = IntentFilter(DownloadService.PAUSE_ALL)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(heard, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(heard, filter)
            }
            downloadButtons = heard
        } catch (e: Exception) {
            // The buttons do nothing; the Downloads page still has them.
        }
    }

    private fun watchNetwork() {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(n: Network, caps: NetworkCapabilities) {
                val wifi = wifiNow(cm, caps)
                val info = networkInfo(cm, n, caps)
                main.post {
                    channel?.invokeMethod("network", wifi)
                    channel?.invokeMethod("networkInfo", info)
                }
            }

            override fun onLost(n: Network) {
                val info = networkInfo()
                main.post {
                    channel?.invokeMethod("network", onWifi())
                    channel?.invokeMethod("networkInfo", info)
                }
            }
        }
        try {
            cm.registerDefaultNetworkCallback(callback)
            network = callback
        } catch (e: Exception) {
            // Without the callback, Dart asks once at the start.
        }
        // Data Saver turned on or off, or Watcher let through it, while Watcher is open. Android
        // tells only receivers registered by an app that's running; on coming back, onResume asks.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            val saver = object : BroadcastReceiver() {
                override fun onReceive(context: Context, intent: Intent) {
                    channel?.invokeMethod("networkInfo", networkInfo())
                }
            }
            val filter = IntentFilter(ConnectivityManager.ACTION_RESTRICT_BACKGROUND_CHANGED)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    registerReceiver(saver, filter, Context.RECEIVER_NOT_EXPORTED)
                } else {
                    registerReceiver(saver, filter)
                }
                saverWatch = saver
            } catch (e: Exception) {
                // Heard on coming back to Watcher instead.
            }
        }
    }
}
