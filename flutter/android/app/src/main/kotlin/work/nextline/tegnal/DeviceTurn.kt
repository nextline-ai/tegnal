package work.nextline.tegnal

import android.content.Context
import android.hardware.SensorManager
import android.provider.Settings
import android.view.OrientationEventListener
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

/**
 * Which way the phone is held, while the app itself stays upright: video mode's full player keeps the
 * screen upright and turns only the picture, as the sensor says. Sends 0 (upright), 90 (turned so its
 * left side is up) or 270 (right side up), only when that changes, with a margin so a phone held near
 * 45 degrees does not flip back and forth. Nothing is sent while the person has locked rotation.
 */
object DeviceTurn {
    fun register(context: Context, messenger: BinaryMessenger) {
        EventChannel(messenger, "work.nextline.tegnal/deviceTurn").setStreamHandler(object : EventChannel.StreamHandler {
            private var listener: OrientationEventListener? = null
            private var last = -1

            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                last = -1
                listener = object : OrientationEventListener(context, SensorManager.SENSOR_DELAY_UI) {
                    override fun onOrientationChanged(degrees: Int) {
                        if (degrees == ORIENTATION_UNKNOWN) return
                        val locked = Settings.System.getInt(context.contentResolver, Settings.System.ACCELEROMETER_ROTATION, 1) == 0
                        if (locked) return
                        val turn = when {
                            degrees in 60..120 -> 90
                            degrees in 240..300 -> 270
                            degrees <= 25 || degrees >= 335 -> 0
                            else -> return
                        }
                        if (turn == last) return
                        last = turn
                        events.success(turn)
                    }
                }.also { if (it.canDetectOrientation()) it.enable() }
            }

            override fun onCancel(arguments: Any?) {
                listener?.disable()
                listener = null
            }
        })
    }
}
