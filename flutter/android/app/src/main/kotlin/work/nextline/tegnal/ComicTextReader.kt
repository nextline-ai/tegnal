package work.nextline.tegnal

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import java.io.File
import java.nio.FloatBuffer
import java.nio.LongBuffer

/**
 * Reads comic lettering with two downloaded models instead of ML Kit's page-wide reading (`ComicTextReader`
 * on iOS): a detector finds each block of lettering (inside a balloon or not), and a recognizer made
 * for comics reads each Japanese block whole, vertical columns and furigana included. ML Kit reads printed
 * lines well but splits or misreads vertical balloon text; these models were trained on comic pages.
 *
 * The models: comic-text-detector's text-block and text-mask outputs (GPL-3.0, by dmMaze; its
 * author's published ONNX weights, pruned to those outputs) and manga-ocr-base (ViT encoder + BERT decoder, Apache-2.0,
 * by kha-white, int8), as ONNX files the app downloads in Translation settings
 * (`ComicTextModelStore` in Dart). Every language and image mode use them once they are here (Japanese with
 * Manga OCR, other scripts block by block with ML Kit); AI translation needs them. Nothing leaves the device.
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

    /** How each block of a page is read (`ComicTextReader.Recognizer` on iOS). */
    sealed interface Recognizer {
        /** Manga OCR: a Japanese work. */
        data object Japanese : Recognizer

        /** ML Kit on each block with the recognizer for the work's [language] (ML Kit's code: "en", "ko", "zh"…). */
        data class Known(val language: String) : Recognizer

        /** No language is known (image mode, a work without one): each block's script picks its reader. */
        data object Script : Recognizer
    }

    /**
     * How a page of a work in [language] (ML Kit's code; null when unknown) is read with the models, or
     * null when it is not: a Japanese work with Manga OCR, any other known language with ML Kit on each
     * block, no known language by each block's script. A work already in the [target] language is not
     * read. Pages of any shape are read: a long strip or a wide page is detected in tiles ([ComicTextDecoding.tiles]).
     */
    fun recognizer(language: String?, target: String): Recognizer? {
        if (language == PageText.JAPANESE) return if (target == PageText.JAPANESE) null else Recognizer.Japanese
        if (language == target) return null
        return if (language != null) Recognizer.Known(language) else Recognizer.Script
    }

    /**
     * The detector's findings on one page: its blocks, and the page and text mask that place each
     * translation. A page read a second time (in another language) reuses them instead of detecting again.
     */
    class Detection(val blocks: List<ComicTextDecoding.Block>, val page: ComicTextTypesetting.Page?, val mask: FloatArray?)

    /**
     * The detector's blocks and text mask for [argb] at [width] × [height]. A page much longer than wide (a webtoon
     * strip) or much wider than tall is detected tile by tile ([ComicTextDecoding.tiles], at most [limit] tiles); the
     * tiles' blocks come back once each in the page's coordinates and their masks make one mask for the page.
     */
    fun detect(argb: IntArray, width: Int, height: Int, models: Models, limit: Int = ComicTextDecoding.MAXIMUM_TILES): Detection {
        val tiles = ComicTextDecoding.tiles(width, height, limit)
        if (tiles.size == 1) {
            val (rows, values) = models.detect(ComicTextPixels.detectorInput(argb, width, height))
            val (drawnWidth, drawnHeight) = ComicTextDecoding.drawnSize(width, height)
            val page = values?.let { ComicTextTypesetting.Page.of(argb, width, height) }
            val mask = page?.let {
                ComicTextTypesetting.mask(values, ComicTextDecoding.DETECTOR_SIDE, drawnWidth.toDouble(), drawnHeight.toDouble(), it.width, it.height)
            }
            return Detection(ComicTextDecoding.blocks(rows, drawnWidth.toDouble(), drawnHeight.toDouble()), page, mask)
        }
        val found = mutableListOf<List<ComicTextDecoding.Block>>()
        var page: ComicTextTypesetting.Page? = null
        var mask: FloatArray? = null
        for (tile in tiles) {
            val (rows, values) = models.detect(ComicTextPixels.detectorInput(argb, width, height, area = tile))
            val (drawnWidth, drawnHeight) = ComicTextDecoding.drawnSize(tile.width, tile.height)
            found.add(ComicTextDecoding.blocks(rows, drawnWidth.toDouble(), drawnHeight.toDouble()))
            if (values == null) continue
            val measured = page ?: ComicTextTypesetting.Page.of(argb, width, height, ComicTextTypesetting.analysisSize(width, height, tiled = true))
                .also { page = it }
            val into = mask ?: FloatArray(measured.width * measured.height).also { mask = it }
            val area = ComicTextTypesetting.Area(
                tile.left.toDouble() / width, tile.top.toDouble() / height, tile.width.toDouble() / width, tile.height.toDouble() / height,
            )
            ComicTextTypesetting.stamp(values, ComicTextDecoding.DETECTOR_SIDE, drawnWidth.toDouble(), drawnHeight.toDouble(), area, into, measured.width, measured.height)
        }
        return Detection(ComicTextDecoding.merged(found, tiles, width, height), if (mask == null) null else page, mask)
    }

    /**
     * The standard text recognition of [area] (the given page's pixels) with the recognizer for
     * [language], or by script when it is null; the lines come back in the given page's pixels.
     * ML Kit in the app, a stand-in in tests.
     */
    fun interface BlockText {
        fun read(area: PageText.Box, language: String?): List<PageText.Piece>
    }

    /**
     * The page's lettering, one piece per block (or per balloon of a block that runs over two) in the
     * page's pixels, unordered: the reader's balloon layout orders them. Each piece comes with where its
     * translation goes ([ComicTextTypesetting]) when the detector gave its text mask. [argb] holds the
     * page at [width] × [height]; [scale] page pixels per given pixel, when the page was decoded smaller.
     * Blocks are read as [recognizer] says; [blockText] reads them for the recognizers other than Manga OCR.
     */
    fun readTypeset(
        argb: IntArray, width: Int, height: Int, models: Models, scale: Double = 1.0,
        recognizer: Recognizer = Recognizer.Japanese, detection: Detection? = null,
        read: ((List<Pair<PageText.Piece, ComicTextTypesetting.Layout?>>) -> Unit)? = null, blockText: BlockText? = null,
    ): List<Pair<PageText.Piece, ComicTextTypesetting.Layout?>> {
        val found = detection ?: detect(argb, width, height, models)
        fun scaled(box: PageText.Box) = PageText.Box(
            (box.left * scale).toInt(), (box.top * scale).toInt(), Math.ceil(box.right * scale).toInt(), Math.ceil(box.bottom * scale).toInt(),
        )
        fun layout(area: ComicTextTypesetting.Area, vertical: Boolean, lines: Int): ComicTextTypesetting.Layout? {
            val page = found.page ?: return null
            val mask = found.mask ?: return null
            return ComicTextTypesetting.layout(area, page, mask, vertical, lines)
        }
        /** A block read whole by Manga OCR. */
        fun japanese(block: ComicTextDecoding.Block): Pair<PageText.Piece, ComicTextTypesetting.Layout?>? {
            val crop = ComicTextDecoding.pixels(block, width, height)
            val input = ComicTextPixels.recognizerInput(argb, width, crop) ?: return null
            val text = ComicTextDecoding.text(models.recognize(input), models.vocabulary)
            if (text.none(Char::isLetter)) return null
            val box = scaled(crop)
            val (vertical, lines) = ComicTextDecoding.layout(box.width.toDouble(), box.height.toDouble(), text.codePointCount(0, text.length))
            val area = ComicTextTypesetting.Area(block.left, block.top, block.width, block.height)
            return PageText.Piece(box, text, PageText.JAPANESE, lines, confidence = block.score, vertical = vertical) to layout(area, vertical, lines)
        }
        val pieces = mutableListOf<Pair<PageText.Piece, ComicTextTypesetting.Layout?>>()
        for (block in found.blocks) {
            val before = pieces.size
            if (recognizer == Recognizer.Japanese) {
                japanese(block)?.let(pieces::add)
            } else {
                // ML Kit reads the block on its own, in the work's language or by script; kana (no language known)
                // and a tall block it reads nothing of go to Manga OCR.
                val language = (recognizer as? Recognizer.Known)?.language
                val lines = blockText?.read(ComicTextDecoding.readingArea(block, width, height), language).orEmpty()
                val crop = ComicTextDecoding.pixels(block, width, height)
                val tall = block.height * height > block.width * width * 1.15
                when (ComicTextDecoding.reader(lines.joinToString("") { it.text }, tall, language)) {
                    ComicTextDecoding.BlockReader.NONE -> Unit
                    ComicTextDecoding.BlockReader.MANGA_OCR -> japanese(block)?.takeIf { ComicTextDecoding.hasCjk(it.first.text) }?.let(pieces::add)
                    ComicTextDecoding.BlockReader.TEXT_RECOGNITION -> {
                        // Lines of two balloons the detector took as one block become two pieces, each set over its own lettering.
                        val groups = PageText.layout(lines, tight = true, keepUncertain = true)
                        for (group in groups) {
                            val box = if (groups.size == 1) crop else ComicTextDecoding.groupBox(group.box, crop)
                            val area = if (groups.size == 1) ComicTextTypesetting.Area(block.left, block.top, block.width, block.height)
                            else ComicTextTypesetting.Area(box.left.toDouble() / width, box.top.toDouble() / height, box.width.toDouble() / width, box.height.toDouble() / height)
                            val piece = PageText.Piece(scaled(box), group.text, group.language, group.lines, confidence = block.score, vertical = group.vertical)
                            pieces.add(piece to layout(area, group.vertical, group.lines))
                        }
                    }
                }
            }
            // Each block's pieces as soon as it is read, so the reader can show them before the page is done.
            if (read != null && pieces.size > before) read(pieces.subList(before, pieces.size).toList())
        }
        return pieces
    }

    /** [readTypeset] without the layouts. */
    fun read(argb: IntArray, width: Int, height: Int, models: Models, scale: Double = 1.0): List<PageText.Piece> =
        readTypeset(argb, width, height, models, scale).map { it.first }
}
