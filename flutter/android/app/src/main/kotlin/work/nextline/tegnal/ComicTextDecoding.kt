package work.nextline.tegnal

import kotlin.math.exp
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * The comic text models' arithmetic (`ComicTextDecoding` on iOS), kept apart from ONNX Runtime and
 * Android so JVM tests check it against the Python reference (docs/ocr/model/reference.py).
 */
object ComicTextDecoding {
    const val DETECTOR_SIDE = 640
    const val RECOGNIZER_SIDE = 224
    const val START = 2
    const val END = 3
    const val FIRST_TEXT = 5
    const val MAXIMUM_LENGTH = 300
    const val LABELS = 3

    /** Lettering found at or above this score is read; balloons need more to count. */
    const val TEXT_THRESHOLD = 0.3f
    const val BUBBLE_THRESHOLD = 0.4f

    enum class Kind { BUBBLE, BALLOON_TEXT, FREE_TEXT }

    /** One find, normalized to the image with a top-left origin. */
    data class Block(val kind: Kind, val score: Float, val left: Double, val top: Double, val right: Double, val bottom: Double) {
        val width get() = right - left
        val height get() = bottom - top
    }

    /**
     * RT-DETR: per query a sigmoid score for each class, and a box as normalized centre and size.
     * Overlapping finds of the same kind (lettering or balloon) keep the stronger one.
     */
    fun blocks(logits: FloatArray, boxes: FloatArray): List<Block> {
        val queries = minOf(logits.size / LABELS, boxes.size / 4)
        val found = mutableListOf<Block>()
        for (query in 0 until queries) {
            var best = 0
            var score = Float.NEGATIVE_INFINITY
            for (label in 0 until LABELS) {
                val value = logits[query * LABELS + label]
                if (value > score) { score = value; best = label }
            }
            val probability = (1 / (1 + exp(-score.toDouble()))).toFloat()
            val kind = Kind.entries[best]
            if (probability < (if (kind == Kind.BUBBLE) BUBBLE_THRESHOLD else TEXT_THRESHOLD)) continue
            val cx = boxes[query * 4].toDouble()
            val cy = boxes[query * 4 + 1].toDouble()
            val w = boxes[query * 4 + 2].toDouble()
            val h = boxes[query * 4 + 3].toDouble()
            val left = maxOf(0.0, cx - w / 2)
            val top = maxOf(0.0, cy - h / 2)
            val right = minOf(1.0, cx + w / 2)
            val bottom = minOf(1.0, cy + h / 2)
            if (right - left <= 0.002 || bottom - top <= 0.002) continue
            found.add(Block(kind, probability, left, top, right, bottom))
        }
        val kept = mutableListOf<Block>()
        for (block in found.sortedByDescending { it.score }) {
            val textual = block.kind != Kind.BUBBLE
            if (kept.none { (it.kind != Kind.BUBBLE) == textual && overlap(it, block) > 0.6 }) kept.add(block)
        }
        return kept
    }

    /** Intersection over the smaller box. */
    fun overlap(a: Block, b: Block): Double {
        val width = minOf(a.right, b.right) - maxOf(a.left, b.left)
        val height = minOf(a.bottom, b.bottom) - maxOf(a.top, b.top)
        if (width <= 0 || height <= 0) return 0.0
        return width * height / maxOf(1e-9, minOf(a.width * a.height, b.width * b.height))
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
     * Blocks in Japanese reading order where no panel layout is at hand: rows from the top, each row
     * right to left.
     */
    fun ordered(pieces: List<PageText.Piece>): List<PageText.Piece> {
        val waiting = pieces.sortedBy { it.box.top }.toMutableList()
        val ordered = mutableListOf<PageText.Piece>()
        while (waiting.isNotEmpty()) {
            val first = waiting.first()
            val row = waiting.takeWhile { it.box.top <= first.box.centerY }
            ordered += row.sortedByDescending { it.box.centerX }
            repeat(row.size) { waiting.removeAt(0) }
        }
        return ordered
    }

    /** Pixels of a box given in normalized coordinates, as the reference crops: start floored, end rounded. */
    fun pixels(block: Block, width: Int, height: Int): PageText.Box {
        val left = maxOf(0, (block.left * width).toInt())
        val top = maxOf(0, (block.top * height).toInt())
        val right = minOf(width, (block.right * width).roundToInt())
        val bottom = minOf(height, (block.bottom * height).roundToInt())
        return PageText.Box(left, top, right, bottom)
    }
}

/**
 * The models' inputs from ARGB pixels (Android's `Bitmap.getPixels`, Java's `BufferedImage.getRGB`).
 * Resizing follows Pillow's bilinear filter, which widens its support when shrinking, as the
 * reference does; transparent pixels sit on white.
 */
object ComicTextPixels {
    /** The whole page stretched to the detector's square, RGB scaled to 0…1, planar [3, side, side]. */
    fun detectorInput(argb: IntArray, width: Int, height: Int, side: Int = ComicTextDecoding.DETECTOR_SIDE): FloatArray {
        val plane = side * side
        val output = FloatArray(3 * plane)
        for (channel in 0 until 3) {
            val shift = 16 - 8 * channel
            val resized = resize({ x, y -> channel(argb[y * width + x], shift) }, width, height, side, side)
            for (i in 0 until plane) output[channel * plane + i] = resized[i] / 255f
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
