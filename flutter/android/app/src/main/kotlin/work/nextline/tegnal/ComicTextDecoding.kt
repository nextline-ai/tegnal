package work.nextline.tegnal

import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * The comic text models' arithmetic (`ComicTextDecoding` on iOS), kept apart from ONNX Runtime and
 * Android so JVM tests check it against the Python reference (docs/ocr/model/ctd.py, reference.py).
 */
object ComicTextDecoding {
    const val DETECTOR_SIDE = 1024
    const val RECOGNIZER_SIDE = 224
    const val START = 2
    const val END = 3
    const val FIRST_TEXT = 5
    const val MAXIMUM_LENGTH = 300

    /** Per row: centre x, centre y, width, height (square pixels), objectness, two class scores. */
    const val ROW_LENGTH = 7

    /** A block is read when objectness × its better class score reaches this. */
    const val THRESHOLD = 0.4f

    /** Of two blocks overlapping more than this (intersection over union), the weaker is dropped. */
    const val DUPLICATE_OVERLAP = 0.35

    /** Each side of a block's crop grows by this share of its size. */
    const val CROP_MARGIN = 0.05

    /** One find, normalized to the image with a top-left origin. */
    data class Block(val score: Float, val left: Double, val top: Double, val right: Double, val bottom: Double) {
        val width get() = right - left
        val height get() = bottom - top
    }

    /**
     * comic-text-detector's text-block rows as blocks normalized to the page, strongest first,
     * overlaps removed. The page was drawn at [drawnWidth] × [drawnHeight] from the square's
     * top-left corner.
     */
    fun blocks(rows: FloatArray, drawnWidth: Double, drawnHeight: Double): List<Block> {
        if (drawnWidth <= 0 || drawnHeight <= 0) return emptyList()
        val found = mutableListOf<Block>()
        for (row in 0 until rows.size / ROW_LENGTH) {
            val base = row * ROW_LENGTH
            val score = rows[base + 4] * maxOf(rows[base + 5], rows[base + 6])
            if (score < THRESHOLD) continue
            val cx = rows[base].toDouble()
            val cy = rows[base + 1].toDouble()
            val w = rows[base + 2].toDouble()
            val h = rows[base + 3].toDouble()
            val left = maxOf(0.0, (cx - w / 2) / drawnWidth)
            val top = maxOf(0.0, (cy - h / 2) / drawnHeight)
            val right = minOf(1.0, (cx + w / 2) / drawnWidth)
            val bottom = minOf(1.0, (cy + h / 2) / drawnHeight)
            if ((right - left) * drawnWidth < 2 || (bottom - top) * drawnHeight < 2) continue
            found.add(Block(score, left, top, right, bottom))
        }
        val kept = mutableListOf<Block>()
        for (block in found.sortedByDescending { it.score }) {
            if (kept.none { union(it, block, drawnWidth, drawnHeight) > DUPLICATE_OVERLAP }) kept.add(block)
        }
        return kept
    }

    /** Intersection over union, measured in the square's pixels. */
    fun union(a: Block, b: Block, width: Double, height: Double): Double {
        val w = minOf(a.right, b.right) - maxOf(a.left, b.left)
        val h = minOf(a.bottom, b.bottom) - maxOf(a.top, b.top)
        if (w <= 0 || h <= 0) return 0.0
        val shared = w * width * h * height
        val both = a.width * width * a.height * height + b.width * width * b.height * height - shared
        return if (both > 0) shared / both else 0.0
    }

    /** The size the page is drawn at in the detector's square: its long side fills it. */
    fun drawnSize(width: Int, height: Int, side: Int = DETECTOR_SIDE): Pair<Int, Int> {
        val scale = side.toDouble() / maxOf(width, height, 1)
        return maxOf(1, (width * scale).roundToInt()) to maxOf(1, (height * scale).roundToInt())
    }

    /**
     * Greedy decoding from [CLS] to [SEP]. [step] gives the logits of the last position for the ids
     * so far. A token that would repeat any run of three tokens already written is skipped, as the
     * model's own `no_repeat_ngram_size = 3` does.
     */
    fun greedy(step: (LongArray) -> FloatArray): List<Int> {
        val ids = mutableListOf(START)
        while (ids.size < MAXIMUM_LENGTH) {
            val logits = step(LongArray(ids.size) { ids[it].toLong() })
            if (ids.size >= 2) {
                val a = ids[ids.size - 2]
                val b = ids[ids.size - 1]
                for (index in 0 until ids.size - 2) {
                    if (ids[index] == a && ids[index + 1] == b && ids[index + 2] < logits.size) logits[ids[index + 2]] = Float.NEGATIVE_INFINITY
                }
            }
            var token = 0
            for (index in 1 until logits.size) if (logits[index] > logits[token]) token = index
            if (logits.isEmpty() || token == END) break
            ids.add(token)
        }
        return ids.drop(1)
    }

    private val dots = Regex("[・.．…]{2,}|…")

    /**
     * manga-ocr's cleanup: no spaces, ASCII as full-width. Runs of dots become one ellipsis, which
     * translation reads better than manga-ocr's own full-width dots.
     */
    fun text(ids: List<Int>, vocabulary: List<String>): String {
        val raw = ids.filter { it >= FIRST_TEXT && it < vocabulary.size }.joinToString("") { vocabulary[it] }
        val text = raw.filterNot(Char::isWhitespace).replace(dots, "…")
        return buildString(text.length) {
            for (c in text) append(if (c.code in 0x21..0x7E) (c.code + 0xFEE0).toChar() else c)
        }
    }

    /**
     * How a block of [characters] set in a [width] × [height] box runs: tall blocks are vertical
     * columns; the count of columns (or lines) comes from the character size that fills the box.
     */
    fun layout(width: Double, height: Double, characters: Int): Pair<Boolean, Int> {
        val vertical = height > width * 1.15
        if (characters <= 0 || width <= 0 || height <= 0) return vertical to 1
        val size = sqrt(width * height / (characters * 1.3))
        val across = if (vertical) width else height
        return vertical to maxOf(1, minOf(characters, (across / (size * 1.3)).roundToInt()))
    }

    /**
     * Blocks in reading order where no panel layout is at hand: rows from the top, each row right to
     * left (Japanese) or left to right.
     */
    fun ordered(pieces: List<PageText.Piece>, rtl: Boolean = true): List<PageText.Piece> {
        val waiting = pieces.sortedBy { it.box.top }.toMutableList()
        val ordered = mutableListOf<PageText.Piece>()
        while (waiting.isNotEmpty()) {
            val first = waiting.first()
            val row = waiting.takeWhile { it.box.top <= first.box.centerY }
            ordered += if (rtl) row.sortedByDescending { it.box.centerX } else row.sortedBy { it.box.centerX }
            repeat(row.size) { waiting.removeAt(0) }
        }
        return ordered
    }

    /** Which reader a block goes to after ML Kit read it (`ComicTextDecoding.BlockReader` on iOS). */
    enum class BlockReader { TEXT_RECOGNITION, MANGA_OCR, NONE }

    /**
     * Kana mean Japanese lettering, which Manga OCR reads best, when no language is known ([language]
     * null). A tall block ML Kit read nothing of is vertical lettering it cannot read: Manga OCR tries it
     * when it may be Japanese or Chinese (no language known, or a Chinese work). Anything else ML Kit read
     * stays ML Kit's; a block with nothing read is left alone.
     */
    fun reader(text: String, tall: Boolean, language: String?): BlockReader {
        if (language == null && hasKana(text)) return BlockReader.MANGA_OCR
        if (text.any(Char::isLetter)) return BlockReader.TEXT_RECOGNITION
        val mayBeVerticalCjk = language == null || language == PageText.CHINESE
        return if (tall && mayBeVerticalCjk) BlockReader.MANGA_OCR else BlockReader.NONE
    }

    fun hasKana(text: String) = text.any { it in 'ぁ'..'ゖ' || it in 'ァ'..'ヺ' }

    /** Kana or Han: what Manga OCR's reading must hold to be kept for a block it read in place of ML Kit. */
    fun hasCjk(text: String) = hasKana(text) || text.any { it in '一'..'鿿' || it in '㐀'..'䶿' }

    /** Each side of the area ML Kit reads a block in grows by this share of the block: letters at an image's edge get lost. */
    const val READING_MARGIN = 0.12

    /** The pixels ML Kit reads a block in, on a [width] × [height] page. */
    fun readingArea(block: Block, width: Int, height: Int): PageText.Box {
        val padX = block.width * READING_MARGIN
        val padY = block.height * READING_MARGIN
        return PageText.Box(
            maxOf(0, ((block.left - padX) * width).toInt()), maxOf(0, ((block.top - padY) * height).toInt()),
            minOf(width, ((block.right + padX) * width).roundToInt()), minOf(height, ((block.bottom + padY) * height).roundToInt()),
        )
    }

    /**
     * The box of one balloon's lines inside a block that runs over two: grown by a quarter of its short
     * side (recognized lines hug the letters; the mask's strokes reach a little past them), kept inside
     * the block's [crop].
     */
    fun groupBox(lines: PageText.Box, crop: PageText.Box): PageText.Box {
        val grow = (minOf(lines.width, lines.height) * 0.25).roundToInt()
        val box = PageText.Box(
            maxOf(lines.left - grow, crop.left), maxOf(lines.top - grow, crop.top),
            minOf(lines.right + grow, crop.right), minOf(lines.bottom + grow, crop.bottom),
        )
        return if (box.width > 0 && box.height > 0) box else lines
    }

    /**
     * Pixels of a block, grown by [CROP_MARGIN] on each side, as the reference crops: start floored,
     * end rounded.
     */
    fun pixels(block: Block, width: Int, height: Int): PageText.Box {
        val padX = block.width * CROP_MARGIN
        val padY = block.height * CROP_MARGIN
        val left = maxOf(0, ((block.left - padX) * width).toInt())
        val top = maxOf(0, ((block.top - padY) * height).toInt())
        val right = minOf(width, ((block.right + padX) * width).roundToInt())
        val bottom = minOf(height, ((block.bottom + padY) * height).roundToInt())
        return PageText.Box(left, top, right, bottom)
    }
}

object ComicTextPixels {
    /**
     * The page for comic-text-detector: scaled so its long side fills the square, drawn from the
     * top-left corner on black, RGB scaled to 0…1, planar [3, side, side].
     */
    fun detectorInput(argb: IntArray, width: Int, height: Int, side: Int = ComicTextDecoding.DETECTOR_SIDE): FloatArray {
        val (drawnWidth, drawnHeight) = ComicTextDecoding.drawnSize(width, height, side)
        val plane = side * side
        val output = FloatArray(3 * plane)
        for (channel in 0 until 3) {
            val shift = 16 - 8 * channel
            val resized = resize({ x, y -> channel(argb[y * width + x], shift) }, width, height, drawnWidth, drawnHeight)
            for (y in 0 until drawnHeight) {
                for (x in 0 until drawnWidth) output[channel * plane + y * side + x] = resized[y * drawnWidth + x] / 255f
            }
        }
        return output
    }

    /**
     * manga-ocr's input: the crop in grey, stretched to its square, (x / 255 − 0.5) / 0.5 copied to
     * three channels. Null for a crop too small to hold lettering.
     */
    fun recognizerInput(argb: IntArray, width: Int, crop: PageText.Box, side: Int = ComicTextDecoding.RECOGNIZER_SIDE): FloatArray? {
        if (crop.width < 4 || crop.height < 4) return null
        val resized = resize({ x, y -> gray(argb[(crop.top + y) * width + crop.left + x]) }, crop.width, crop.height, side, side)
        val plane = side * side
        val output = FloatArray(3 * plane)
        for (i in 0 until plane) {
            val value = (resized[i] / 255f - 0.5f) / 0.5f
            output[i] = value
            output[plane + i] = value
            output[2 * plane + i] = value
        }
        return output
    }

    private fun channel(pixel: Int, shift: Int): Int {
        val value = pixel shr shift and 0xFF
        val alpha = pixel ushr 24
        return if (alpha == 255) value else (value * alpha + 255 * (255 - alpha) + 127) / 255
    }

    /** Pillow's `L`: ITU-R 601-2 luma in fixed point. */
    fun gray(pixel: Int): Int {
        val r = channel(pixel, 16)
        val g = channel(pixel, 8)
        val b = channel(pixel, 0)
        return (r * 19595 + g * 38470 + b * 7471 + 0x8000) shr 16
    }

    /** Taps and weights of one axis, Pillow's `precompute_coeffs` with the triangle filter. */
    private class Taps(val start: IntArray, val count: IntArray, val weights: Array<DoubleArray>)

    private fun taps(input: Int, output: Int): Taps {
        val scale = input.toDouble() / output
        val filterScale = maxOf(1.0, scale)
        val support = filterScale
        val start = IntArray(output)
        val count = IntArray(output)
        val weights = Array(output) { DoubleArray(0) }
        for (x in 0 until output) {
            val centre = (x + 0.5) * scale
            val first = maxOf(0, (centre - support + 0.5).toInt())
            val last = minOf(input, (centre + support + 0.5).toInt())
            val k = DoubleArray(maxOf(0, last - first))
            var total = 0.0
            for (i in k.indices) {
                val distance = kotlin.math.abs((i + first - centre + 0.5) / filterScale)
                k[i] = if (distance < 1) 1 - distance else 0.0
                total += k[i]
            }
            if (total != 0.0) for (i in k.indices) k[i] /= total
            start[x] = first
            count[x] = k.size
            weights[x] = k
        }
        return Taps(start, count, weights)
    }

    private fun clip(value: Double): Int = when {
        value <= 0 -> 0
        value >= 255 -> 255
        else -> (value + 0.5).toInt()
    }

    /** One 8-bit plane resized: horizontally, then vertically, each pass rounded as Pillow's are. */
    fun resize(read: (Int, Int) -> Int, width: Int, height: Int, newWidth: Int, newHeight: Int): IntArray {
        val across = taps(width, newWidth)
        val wide = IntArray(newWidth * height)
        for (y in 0 until height) {
            for (x in 0 until newWidth) {
                val k = across.weights[x]
                val first = across.start[x]
                var sum = 0.0
                for (i in 0 until across.count[x]) sum += read(first + i, y) * k[i]
                wide[y * newWidth + x] = clip(sum)
            }
        }
        if (newHeight == height) return wide
        val down = taps(height, newHeight)
        val output = IntArray(newWidth * newHeight)
        for (y in 0 until newHeight) {
            val k = down.weights[y]
            val first = down.start[y]
            for (x in 0 until newWidth) {
                var sum = 0.0
                for (i in 0 until down.count[y]) sum += wide[(first + i) * newWidth + x] * k[i]
                output[y * newWidth + x] = clip(sum)
            }
        }
        return output
    }
}
