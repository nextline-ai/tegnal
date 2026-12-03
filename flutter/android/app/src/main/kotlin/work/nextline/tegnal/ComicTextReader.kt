package work.nextline.tegnal

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import java.io.File
import java.nio.FloatBuffer
import java.nio.LongBuffer

/**
 * Reads Japanese comic lettering with two downloaded models instead of ML Kit (`ComicTextReader` on
 * iOS): a detector finds each block of lettering (inside a balloon or not), and a recognizer made
 * for comics reads each block whole, vertical columns and furigana included. ML Kit reads printed
 * lines well but splits or misreads vertical balloon text; these models were trained on comic pages.
 *
 * The models: comic-text-detector's text-block and text-mask outputs (GPL-3.0, by dmMaze; its
 * author's published ONNX weights, pruned to those outputs) and manga-ocr-base (ViT encoder + BERT decoder, Apache-2.0,
 * by kha-white, int8), as ONNX files the app downloads in Translation settings
 * (`ComicTextModelStore` in Dart). Only Japanese works use them. Nothing leaves the device.
 *
 * Uses no Android types, so a JVM test runs the whole pipeline on sample pages.
 */
object ComicTextReader {
    /** The installed models, loaded once and kept while their folder and version stay the same. */
    class Models(folder: File) : AutoCloseable {
        private val environment = OrtEnvironment.getEnvironment()
        private val options = OrtSession.SessionOptions().apply {
            setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            setIntraOpNumThreads(Runtime.getRuntime().availableProcessors().coerceIn(1, 4))
        }
        private val detector = environment.createSession(File(folder, "detector.onnx").path, options)
        private val encoder = environment.createSession(File(folder, "ocr-encoder.onnx").path, options)
        private val decoder = environment.createSession(File(folder, "ocr-decoder.onnx").path, options)
        val vocabulary: List<String> = File(folder, "vocab.txt").readText().split("\n").let { if (it.lastOrNull() == "") it.dropLast(1) else it }

        private fun floats(result: OrtSession.Result, name: String): FloatArray {
            val tensor = result.get(name).orElseThrow { IllegalStateException("The model gave no $name.") } as OnnxTensor
            val buffer = tensor.floatBuffer
            return FloatArray(buffer.remaining()).also { buffer.get(it) }
        }

        /**
         * The detector's rows [64512 × 7] and its text mask [1024 × 1024] for a
         * [ComicTextPixels.detectorInput]; the mask is null for a detector without one.
         */
        fun detect(input: FloatArray): Pair<FloatArray, FloatArray?> {
            val side = ComicTextDecoding.DETECTOR_SIDE.toLong()
            OnnxTensor.createTensor(environment, FloatBuffer.wrap(input), longArrayOf(1, 3, side, side)).use { pixels ->
                detector.run(mapOf("images" to pixels)).use { result ->
                    val mask = if (result.get("seg").isPresent) floats(result, "seg") else null
                    return floats(result, "blk") to mask
                }
            }
        }

        /** The token ids read from a [ComicTextPixels.recognizerInput]. */
        fun recognize(input: FloatArray): List<Int> {
            val side = ComicTextDecoding.RECOGNIZER_SIDE.toLong()
            OnnxTensor.createTensor(environment, FloatBuffer.wrap(input), longArrayOf(1, 3, side, side)).use { pixels ->
                encoder.run(mapOf("pixels" to pixels)).use { encoded ->
                    val hidden = encoded.get("hidden").orElseThrow { IllegalStateException("The model gave no hidden state.") } as OnnxTensor
                    // No cache of past steps: each step reads the whole sequence so far, as the exported decoder expects.
                    return ComicTextDecoding.greedy { ids ->
                        OnnxTensor.createTensor(environment, LongBuffer.wrap(ids), longArrayOf(1, ids.size.toLong())).use { tensor ->
                            decoder.run(mapOf("ids" to tensor, "hidden" to hidden)).use { step -> floats(step, "logits") }
                        }
                    }
                }
            }
        }

        override fun close() {
            detector.close()
            encoder.close()
            decoder.close()
            options.close()
        }
    }

    private var models: Models? = null
    private var loaded: String? = null

    /** The models in [folder], loaded on first use; a new [version] loads them again. */
    @Synchronized
    fun models(folder: File, version: Int): Models {
        val key = "${folder.path}#$version"
        models?.let { if (loaded == key) return it }
        forget()
        return Models(folder).also {
            models = it
            loaded = key
        }
    }

    /** The models were replaced or deleted: their sessions go. */
    @Synchronized
    fun forget() {
        models?.close()
        models = null
        loaded = null
    }

    /**
     * The page's lettering, one piece per block in the page's pixels, unordered: the reader's
     * balloon layout orders them. Each piece comes with where its translation goes
     * ([ComicTextTypesetting]) when the detector gave its text mask. [argb] holds the page at
     * [width] × [height]; [scale] page pixels per given pixel, when the page was decoded smaller.
     */
    fun readTypeset(argb: IntArray, width: Int, height: Int, models: Models, scale: Double = 1.0): List<Pair<PageText.Piece, ComicTextTypesetting.Layout?>> {
        val (rows, values) = models.detect(ComicTextPixels.detectorInput(argb, width, height))
        val (drawnWidth, drawnHeight) = ComicTextDecoding.drawnSize(width, height)
        val page = values?.let { ComicTextTypesetting.Page.of(argb, width, height) }
        val mask = page?.let {
            ComicTextTypesetting.mask(values, ComicTextDecoding.DETECTOR_SIDE, drawnWidth.toDouble(), drawnHeight.toDouble(), it.width, it.height)
        }
        val pieces = mutableListOf<Pair<PageText.Piece, ComicTextTypesetting.Layout?>>()
        for (block in ComicTextDecoding.blocks(rows, drawnWidth.toDouble(), drawnHeight.toDouble())) {
            val crop = ComicTextDecoding.pixels(block, width, height)
            val input = ComicTextPixels.recognizerInput(argb, width, crop) ?: continue
            val text = ComicTextDecoding.text(models.recognize(input), models.vocabulary)
            if (text.none(Char::isLetter)) continue
            val box = PageText.Box(
                (crop.left * scale).toInt(), (crop.top * scale).toInt(),
                Math.ceil(crop.right * scale).toInt(), Math.ceil(crop.bottom * scale).toInt(),
            )
            val (vertical, lines) = ComicTextDecoding.layout(box.width.toDouble(), box.height.toDouble(), text.codePointCount(0, text.length))
            val area = ComicTextTypesetting.Area(block.left, block.top, block.width, block.height)
            val layout = if (page != null && mask != null) ComicTextTypesetting.layout(area, page, mask, vertical, lines) else null
            pieces.add(PageText.Piece(box, text, PageText.JAPANESE, lines, confidence = block.score, vertical = vertical) to layout)
        }
        return pieces
    }

    /** [readTypeset] without the layouts. */
    fun read(argb: IntArray, width: Int, height: Int, models: Models, scale: Double = 1.0): List<PageText.Piece> =
        readTypeset(argb, width, height, models, scale).map { it.first }
}
