package dev.abhiman.watcher

import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs

// Game controllers. Android already turns their buttons, D-pad and left stick into the keys
// Watcher answers; this adds what it doesn't: telling Dart a controller was seen, and the right
// stick, which Android turns into nothing. Channel "watcher/controller"
// (lib/input/controller.dart).
class Pads(messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "watcher/controller")

    private val told = HashSet<Int>()
    private var stickX = 0f
    private var stickY = 0f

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
        if (isPad(device)) meet(device!!)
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
        if (!told.add(device.id)) return
        channel.invokeMethod("pad", mapOf("name" to device.name))
    }
}
