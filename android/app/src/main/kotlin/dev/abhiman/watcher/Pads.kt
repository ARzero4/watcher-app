package dev.abhiman.watcher

import android.os.Build
import android.os.CombinedVibration
import android.os.VibrationEffect
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

// Game controllers. Android already turns their buttons, D-pad and left stick into the keys
// Watcher answers; this adds what it doesn't: vibrating the controller that was pressed last
// (only while the last key came from one, never for a remote or a keyboard), telling Dart a
// controller was seen (its maker, whether it can vibrate), and the right stick, which Android
// turns into nothing. Channel "watcher/controller" (lib/input/controller.dart).
class Pads(messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "watcher/controller")

    // The controller whose key or stick came last; -1 once a key came from anything else.
    private var last = -1
    private val told = HashSet<Int>()
    private var stickX = 0f
    private var stickY = 0f

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "rumble" -> {
                    val low = call.argument<Number>("low")?.toDouble() ?: 0.0
                    val high = call.argument<Number>("high")?.toDouble() ?: 0.0
                    val ms = call.argument<Number>("ms")?.toLong() ?: 0L
                    result.success(rumble(low, high, ms))
                }
                "stop" -> {
                    stop()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun isPad(device: InputDevice?): Boolean {
        if (device == null || device.isVirtual) return false
        val s = device.sources
        return (s and InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD ||
            (s and InputDevice.SOURCE_JOYSTICK) == InputDevice.SOURCE_JOYSTICK
    }

    // Every key the activity is handed, before Flutter has it.
    fun noteKey(event: KeyEvent) {
        if (event.action != KeyEvent.ACTION_DOWN) return
        val device = event.device
        if (!isPad(device)) {
            last = -1
            return
        }
        meet(device!!)
    }

    // Every motion that isn't a touch: a controller's sticks. The left one Android turns into
    // D-pad keys itself; the right one comes to Dart.
    fun noteMotion(event: MotionEvent) {
        val device = event.device
        if (!isPad(device) || event.action != MotionEvent.ACTION_MOVE) return
        val (ax, ay) = if (device!!.getMotionRange(MotionEvent.AXIS_Z) != null) {
            MotionEvent.AXIS_Z to MotionEvent.AXIS_RZ
        } else {
            MotionEvent.AXIS_RX to MotionEvent.AXIS_RY
        }
        val x = event.getAxisValue(ax)
        val y = event.getAxisValue(ay)
        val moved = abs(x - stickX) > 0.05f || abs(y - stickY) > 0.05f ||
            ((x == 0f && y == 0f) != (stickX == 0f && stickY == 0f))
        if (!moved) return
        meet(device)
        stickX = x
        stickY = y
        channel.invokeMethod("stick", mapOf("x" to x.toDouble(), "y" to y.toDouble()))
    }

    private fun meet(device: InputDevice) {
        last = device.id
        if (!told.add(device.id)) return
        channel.invokeMethod(
            "pad",
            mapOf("vendor" to device.vendorId, "vibrates" to vibrates(device), "name" to device.name),
        )
    }

    private fun vibrates(device: InputDevice): Boolean = try {
        if (Build.VERSION.SDK_INT >= 31) {
            device.vibratorManager.vibratorIds.isNotEmpty()
        } else {
            @Suppress("DEPRECATION")
            device.vibrator.hasVibrator()
        }
    } catch (e: RuntimeException) {
        false
    }

    private fun strength(v: Double) = (v * 255).roundToInt().coerceIn(1, 255)

    // Two motors where the controller has two (the first the heavy, low one), one with the
    // stronger of the two otherwise.
    private fun rumble(low: Double, high: Double, ms: Long): Boolean {
        if (last < 0 || ms <= 0 || ms > 30000 || (low <= 0 && high <= 0)) return false
        val device = InputDevice.getDevice(last) ?: return false
        if (!vibrates(device)) return false
        return try {
            if (Build.VERSION.SDK_INT >= 31) {
                val manager = device.vibratorManager
                val ids = manager.vibratorIds
                val combined = CombinedVibration.startParallel()
                for ((i, id) in ids.withIndex()) {
                    val v = if (ids.size == 2) (if (i == 0) low else high) else max(low, high)
                    if (v > 0) combined.addVibrator(id, VibrationEffect.createOneShot(ms, strength(v)))
                }
                manager.vibrate(combined.combine())
            } else {
                @Suppress("DEPRECATION")
                val vibrator = device.vibrator
                if (Build.VERSION.SDK_INT >= 26) {
                    vibrator.vibrate(VibrationEffect.createOneShot(ms, strength(max(low, high))))
                } else {
                    @Suppress("DEPRECATION")
                    vibrator.vibrate(ms)
                }
            }
            true
        } catch (e: RuntimeException) {
            false
        }
    }

    // Every controller seen goes still: Watcher went to the background, or is closing.
    fun stop() {
        for (id in told) {
            val device = InputDevice.getDevice(id) ?: continue
            try {
                if (Build.VERSION.SDK_INT >= 31) {
                    device.vibratorManager.cancel()
                } else {
                    @Suppress("DEPRECATION")
                    device.vibrator.cancel()
                }
            } catch (e: RuntimeException) {
                // Gone already.
            }
        }
    }
}
