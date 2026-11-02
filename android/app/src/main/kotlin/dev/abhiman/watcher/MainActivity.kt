package dev.abhiman.watcher

import android.Manifest
import android.app.PictureInPictureParams
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Rational
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// What Dart can't reach on its own: the device's ID, picture in picture, screen brightness,
// links, the connection type and the downloads notification. One channel, "watcher/android".
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var autoPip = false
    private var pipRatio = Rational(16, 9)
    private var network: ConnectivityManager.NetworkCallback? = null
    private val main = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "watcher/android")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "deviceId" -> result.success(
                    Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID) ?: ""
                )
                "model" -> result.success(model())
                "nativeLibraryDir" -> result.success(applicationInfo.nativeLibraryDir)
                "launchSettings" -> result.success(launchSettings())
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
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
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
                    )
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        watchNetwork()
    }

    override fun onDestroy() {
        network?.let {
            try {
                getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(it)
            } catch (e: Exception) {
                // Already gone.
            }
        }
        network = null
        channel = null
        super.onDestroy()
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
