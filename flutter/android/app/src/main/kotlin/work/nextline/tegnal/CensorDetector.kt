package work.nextline.tegnal

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.nio.FloatBuffer
import java.util.concurrent.Executors

/**
 * Image Mode's censor on Android: runs a downloaded detection model (ONNX, fp16 weights that load as fp32) on one image,
 * on the device. The image is fitted into the model's square with grey (114) bars, as Ultralytics trains, and the raw
 * output goes back to Dart, which reads the finds (`CensorDecoder`) and covers them. Nothing leaves the device.
 */
object CensorDetector {
    private const val CHANNEL = "work.nextline.tegnal/censor"
    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val environment by lazy { OrtEnvironment.getEnvironment() }
    private val sessions = HashMap<String, OrtSession>()

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "detect" -> {
                    val model = call.argument<String>("model")
                    val image = call.argument<ByteArray>("image")
                    val size = call.argument<Int>("size") ?: 640
                    if (model == null || image == null) return@setMethodCallHandler result.error("request", null, null)
                    executor.execute {
                        val answer = runCatching { detect(model, image, size) }
                        main.post {
                            answer.fold(
                                onSuccess = { if (it == null) result.error("image", null, null) else result.success(it) },
                                onFailure = { result.error("model", it.message, null) },
                            )
                        }
                    }
                }
                // A model was replaced or deleted: its session goes.
                "forget" -> {
                    executor.execute {
                        synchronized(sessions) { sessions.values.forEach { it.close() }; sessions.clear() }
                        main.post { result.success(null) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun session(path: String): OrtSession = synchronized(sessions) {
        sessions.getOrPut(path) {
            val options = OrtSession.SessionOptions().apply {
                setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
                setIntraOpNumThreads(Runtime.getRuntime().availableProcessors().coerceIn(1, 4))
            }
            environment.createSession(path, options)
        }
    }

    /** The image's size and the raw output, or null when the bytes are not an image Android can read. */
    private fun detect(model: String, bytes: ByteArray, size: Int): Map<String, Any>? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        val width = bounds.outWidth
        val height = bounds.outHeight
        if (width <= 0 || height <= 0) return null
        // Read no larger than needed: a power-of-two step that keeps the long side at or above the model's square.
        var sample = 1
        while (maxOf(width, height) / (sample * 2) >= size) sample *= 2
        val decoded = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }) ?: return null
        val scale = size.toDouble() / maxOf(width, height)
        val fitWidth = maxOf(1, Math.round(width * scale).toInt())
        val fitHeight = maxOf(1, Math.round(height * scale).toInt())
        val left = (size - fitWidth) / 2
        val top = (size - fitHeight) / 2
        val square = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        Canvas(square).apply {
            drawColor(Color.rgb(114, 114, 114))
            drawBitmap(decoded, null, Rect(left, top, left + fitWidth, top + fitHeight), Paint(Paint.FILTER_BITMAP_FLAG))
        }
        decoded.recycle()
        val pixels = IntArray(size * size)
        square.getPixels(pixels, 0, size, 0, 0, size, size)
        square.recycle()
        val plane = size * size
        val input = FloatArray(3 * plane)
        for (i in 0 until plane) {
            val p = pixels[i]
            input[i] = ((p shr 16) and 0xFF) / 255f
            input[plane + i] = ((p shr 8) and 0xFF) / 255f
            input[2 * plane + i] = (p and 0xFF) / 255f
        }
        val session = session(model)
        OnnxTensor.createTensor(environment, FloatBuffer.wrap(input), longArrayOf(1, 3, size.toLong(), size.toLong())).use { tensor ->
            session.run(mapOf(session.inputNames.first() to tensor)).use { outputs ->
                val first = outputs.get(0) as OnnxTensor
                val shape = first.info.shape.map { it.toInt() }
                val buffer = first.floatBuffer
                val values = FloatArray(buffer.remaining()).also { buffer.get(it) }
                val second = if (outputs.size() > 1) outputs.get(1) as OnnxTensor else null
                val prototypes = second?.floatBuffer?.let { b -> FloatArray(b.remaining()).also { b.get(it) } }
                return buildMap {
                    put("width", width); put("height", height)
                    put("output", values); put("shape", shape.toIntArray())
                    if (prototypes != null) { put("prototypes", prototypes); put("prototypeShape", second.info.shape.map { it.toInt() }.toIntArray()) }
                }
            }
        }
    }
}
