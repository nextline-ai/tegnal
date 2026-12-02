package work.nextline.tegnal

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.io.File
import kotlin.math.abs

internal class ImprovedPageLayout(
    private val width: Int,
    private val height: Int,
    private val mapWidth: Int,
    private val mapHeight: Int,
    private val pixels: IntArray,
) {
    private val xMargin = maxOf(1, width / 200)
    private val yMargin = maxOf(1, height / 250)
    private val panels by lazy { findPanels() }

    fun isUniform(): Boolean = pixels.all { it == pixels[0] }

    private fun color(x: Int, y: Int): Int {
        val i = (x.toLong() * mapWidth / width).toInt().coerceIn(0, mapWidth - 1)
        val j = (y.toLong() * mapHeight / height).toInt().coerceIn(0, mapHeight - 1)
        return pixels[j * mapWidth + i] and 0xFFFFFF
    }

    fun hasEnclosedPaper(text: PageText.Box): Boolean {
        val x = text.left * mapWidth / width
        val y = text.top * mapHeight / height
        val right = (text.right * mapWidth + width - 1) / width
        val bottom = (text.bottom * mapHeight + height - 1) / height
        val dx = maxOf(right - x, mapWidth / 7)
        val dy = maxOf(bottom - y, mapWidth / 7)
        val left = maxOf(0, x - dx)
        val top = maxOf(0, y - dy)
        val w = minOf(mapWidth, right + dx) - left
        val h = minOf(mapHeight, bottom + dy) - top
        if (w < 1 || h < 1) return false
        val paper = BooleanArray(w * h) { index ->
            val rgb = pixels[(top + index / w) * mapWidth + left + index % w]
            minOf(rgb shr 16 and 255, rgb shr 8 and 255, rgb and 255) >= 187
        }
        val queue = IntArray(paper.size)
        val ink = PageText.Box(x - left, y - top, right - left, bottom - top)
        val samples = listOf(ink.left - 2 to ink.centerY, ink.right + 2 to ink.centerY,
            ink.centerX to ink.top - 2, ink.centerX to ink.bottom + 2)
        for ((sx, sy) in samples) {
            if (sx !in 0 until w || sy !in 0 until h || !paper[sy * w + sx]) continue
            val (box, area) = flood(paper, queue, sy * w + sx, w, h)
            if ((left > 0 && box.left == 0) || (top > 0 && box.top == 0) ||
                (left + w < mapWidth && box.right == w) || (top + h < mapHeight && box.bottom == h)) continue
            if (box.contains(ink) && area > box.area * 0.49 &&
                abs(box.centerX - ink.centerX) <= box.width * 0.23 &&
                abs(box.centerY - ink.centerY) <= box.height * 0.23) return true
        }
        return false
    }

    private fun distance(a: Int, b: Int): Int = maxOf(
        abs((a shr 16) - (b shr 16)),
        abs((a shr 8 and 255) - (b shr 8 and 255)),
        abs((a and 255) - (b and 255)),
    )

    private fun cuts(length: Int, accepts: (Int) -> Boolean): List<Int> {
        val divisions = 160
        val result = mutableListOf<Int>()
        var run = 0
        for (i in 0..divisions) {
            if (i in 12 until 148 && accepts(length * i / divisions)) run++
            else {
                if (run in 3..28 && i - run > 12 && i < 148) result.add(length * (i - run / 2) / divisions)
                run = 0
            }
        }
        return listOf(0) + result + length
    }

    private fun findPanels(): List<PageText.Box> {
        val horizontal = cuts(height) { y ->
            val first = color(width / 10, y)
            (distance(first, 0) < 24 || distance(first, 0xffffff) < 24) &&
                (1..30).all { distance(first, color(width / 10 + width * it * 8 / 300, y)) < 25 }
        }
        return horizontal.zipWithNext().flatMap { (top, bottom) ->
            val vertical = cuts(width) { x ->
                val first = color(x, top + (bottom - top) * 3 / 100)
                (distance(first, 0) < 12 || distance(first, 0xffffff) < 12) &&
                    (1..32).all { distance(first, color(x, top + (bottom - top) * (96 + it * 94) / 3200)) < 13 }
            }
            vertical.zipWithNext().map { (left, right) -> PageText.Box(left, top, right, bottom) }
        }
    }

    private fun PageText.Box.contains(other: PageText.Box) =
        other.left >= left && other.right <= right && other.top >= top && other.bottom <= bottom

    private fun panel(box: PageText.Box): PageText.Box =
        panels.firstOrNull { box.centerX in it.left until it.right && box.centerY in it.top until it.bottom }
            ?: PageText.Box(0, 0, width, height)

    private fun hasColumnDivider(left: PageText.Box, right: PageText.Box): Boolean {
        val gap = right.left - left.right
        if (gap <= 0) return false
        val top = maxOf(left.top, right.top)
        val height = minOf(left.bottom, right.bottom) - top
        return (1..5).any { column ->
            val x = left.right + gap * column / 6
            (1..16).count { row ->
                val sample = color(x, top + height * row / 17)
                ((sample shr 16 and 255) * 0.213 + (sample shr 8 and 255) * 0.715 + (sample and 255) * 0.072) < 255 * 0.35
            } >= 11
        }
    }

    /** [join]: short columns side by side become one balloon; off for blocks read whole already (`ComicTextReader`). */
    fun orderBalloons(balloons: List<PageText.Piece>, rtl: Boolean, join: Boolean = true): List<PageText.Piece> {
        val groups = (if (join) PageText.joinAlignedColumns(balloons, ::hasColumnDivider) else balloons).groupBy { panel(it.box) }
        return groups.keys.sortedWith(compareBy<PageText.Box> { it.top }.thenBy { if (rtl) -it.right else it.left })
            .flatMap { panel ->
                val pending = groups[panel].orEmpty().sortedBy { it.box.centerY }
                val result = mutableListOf<PageText.Piece>()
                var start = 0
                while (start < pending.size) {
                    val first = pending[start].box
                    val wide = rtl && panel.width > panel.height * 1.25
                    val limit = if (wide) first.bottom + panel.height * 34 / 100 else first.centerY + minOf(first.height / 3, height / 28)
                    var end = start + 1
                    while (end < pending.size && (if (wide) pending[end].box.top else pending[end].box.centerY) <= limit) end++
                    result.addAll(pending.subList(start, end).sortedBy { if (rtl) -it.box.centerX else it.box.centerX })
                    start = end
                }
                result
            }
    }

    private fun medianColor(samples: List<Int>): Int {
        fun channel(shift: Int) = samples.map { it shr shift and 255 }.sorted()[samples.size / 2]
        return (channel(16) shl 16) or (channel(8) shl 8) or channel(0)
    }

    fun place(box: PageText.Box, neighbors: List<PageText.Box>): Pair<PageText.Box, Int?> {
        // Estimated panel cuts can bisect captions on flat pages.
        val panel = panel(box).takeIf { it.contains(box) } ?: PageText.Box(0, 0, width, height)
        val initial = PageText.Box(maxOf(panel.left, box.left - xMargin), maxOf(panel.top, box.top - yMargin),
            minOf(panel.right, box.right + xMargin), minOf(panel.bottom, box.bottom + yMargin))
        if (initial.width <= 0 || initial.height <= 0) return box to null
        fun edge(area: PageText.Box): List<Int> = (0..8).flatMap { i ->
            val x = area.left + area.width * i / 8
            val y = area.top + area.height * i / 8
            listOf(color(x, area.top), color(x, area.bottom), color(area.left, y), color(area.right, y))
        }
        val marginX = (box.width * 0.12).coerceIn(width * 0.004, width * 0.014).toInt().coerceAtLeast(1)
        val marginY = (box.height * 0.10).coerceIn(height * 0.004, height * 0.012).toInt().coerceAtLeast(1)
        fun intersects(area: PageText.Box, other: PageText.Box): Boolean =
            other.left < area.right && other.right > area.left && other.top < area.bottom && other.bottom > area.top
        val rings = listOf(2, 1).mapNotNull { scale ->
            val ring = PageText.Box(box.left - marginX * scale, box.top - marginY * scale,
                box.right + marginX * scale, box.bottom + marginY * scale)
            if (panel.contains(ring) && neighbors.none { intersects(ring, it) }) edge(ring) else null
        }
        fun support(background: Int, colors: List<Int>) = colors.count { distance(it, background) <= 26 }
        fun luminance(color: Int): Double =
            ((color shr 16 and 255) * 0.213 + (color shr 8 and 255) * 0.715 + (color and 255) * 0.072) / 255
        val background = (rings + listOf(edge(initial))).firstNotNullOfOrNull { colors ->
            val seed = colors.maxBy { support(it, colors) }
            val paper = colors.filter { distance(it, seed) <= 26 }
            if (paper.size < 30) return@firstNotNullOfOrNull null
            val candidate = medianColor(paper)
            val light = luminance(candidate)
            if (light < 0.53) {
                // Dark paper must continue on both rings and have lighter ink inside.
                if (rings.size != 2 || rings.any { support(candidate, it) < 30 }) return@firstNotNullOfOrNull null
                val lighter = (1..7).sumOf { row ->
                    (1..7).count { column ->
                        val ink = color(box.left + box.width * column / 8, box.top + box.height * row / 8)
                        luminance(ink) >= light + 0.28
                    }
                }
                if (lighter < 4) return@firstNotNullOfOrNull null
            }
            candidate
        } ?: return initial to null
        fun flat(area: PageText.Box) = support(background, edge(area)) >= 34
        var area = initial
        repeat(6) {
            for (side in 0..3) {
                val next = when (side) {
                    0 -> area.copy(left = area.left - xMargin)
                    1 -> area.copy(right = area.right + xMargin)
                    2 -> area.copy(top = area.top - yMargin)
                    else -> area.copy(bottom = area.bottom + yMargin)
                }
                if (panel.contains(next) && neighbors.none { intersects(next, it) } && flat(next)) area = next
            }
        }
        return area to (background or (0xff shl 24))
    }

    data class Interior(val ink: PageText.Box, val label: PageText.Box, val erase: PageText.Box, val background: Int)

    /** Extract enclosed, nearly white paper with centered ink for a focused OCR pass. */
    fun interiors(): List<Interior> {
        val paper = BooleanArray(pixels.size) {
            val color = pixels[it]
            minOf(color shr 16 and 255, color shr 8 and 255, color and 255) > 232
        }
        val interiors = mutableListOf<Interior>()
        val queue = IntArray(paper.size)
        for (start in paper.indices) {
            if (!paper[start]) continue
            val region = flood(paper, queue, start, mapWidth, mapHeight)
            val frame = region.first
            val size = region.second
            val w = frame.width
            val h = frame.height
            if (w < 18 || h < 25 || w > mapWidth * .35 || h > mapHeight * .28 || size < 550 || size > paper.size * .08 ||
                size < frame.area * .48 || w < h * .19 || w > h * 3) continue

            val outside = BooleanArray(w * h) { true }
            val starts = IntArray(h) { w }
            val ends = IntArray(h)
            for (index in 0 until size) {
                val pixel = queue[index]
                val x = pixel % mapWidth - frame.left
                val y = pixel / mapWidth - frame.top
                outside[y * w + x] = false
                starts[y] = minOf(starts[y], x)
                ends[y] = maxOf(ends[y], x + 1)
            }

            var ink: PageText.Box? = null
            var strokes = 0
            val holes = IntArray(outside.size)
            for (index in outside.indices) {
                if (!outside[index]) continue
                val (hole, area) = flood(outside, holes, index, w, h)
                if (hole.left == 0 || hole.top == 0 || hole.right == w || hole.bottom == h || area < 3 || area >= size * .18) continue
                ink = ink?.union(hole) ?: hole
                strokes++
            }
            val text = ink ?: continue
            val widthRatio = text.width.toDouble() / w
            val heightRatio = text.height.toDouble() / h
            val horizontalOffset = abs(text.centerX.toDouble() / w - .5)
            val verticalOffset = abs(text.centerY.toDouble() / h - .5)
            // One large kana and its punctuation can form just two ink islands.
            val shortDialogue = widthRatio in .22..0.60 && heightRatio in .23..0.65 &&
                horizontalOffset <= .10 && verticalOffset <= .095 && size >= frame.area * .56
            if ((strokes < 4 && !shortDialogue) || horizontalOffset > .16 || verticalOffset > .11 ||
                widthRatio !in .03..0.75 || heightRatio !in .22..0.86) continue
            var label = text
            fun fitScore(box: PageText.Box) = box.width * kotlin.math.sqrt(box.height.toDouble())
            for (inset in listOf(.14, .20, .26, .32, .37)) {
                val low = (h * inset).toInt()
                val high = h - low
                val left = (low until high).maxOf { starts[it] } + 3
                val right = (low until high).minOf { ends[it] } - 3
                val candidate = PageText.Box(left, low, right, high)
                if (right > left && fitScore(candidate) > fitScore(label)) label = candidate
            }
            fun place(box: PageText.Box) = PageText.Box(
                ((frame.left + box.left) * width.toDouble() / mapWidth).toInt(),
                ((frame.top + box.top) * height.toDouble() / mapHeight).toInt(),
                Math.ceil((frame.left + box.right) * width.toDouble() / mapWidth).toInt(),
                Math.ceil((frame.top + box.bottom) * height.toDouble() / mapHeight).toInt(),
            )
            val erase = PageText.Box(text.left - 2, text.top - 2, text.right + 2, text.bottom + 2)
            val colors = (0 until 33).map { pixels[queue[it * size / 33]] }
            val background = (0xff shl 24) or medianColor(colors)
            interiors.add(Interior(place(text), place(label), place(erase), background))
        }
        return interiors.sortedByDescending { it.ink.area }.take(20)
    }

    private fun flood(mask: BooleanArray, queue: IntArray, start: Int, width: Int, height: Int): Pair<PageText.Box, Int> {
        var count = 0
        var position = 0
        fun add(index: Int) {
            if (!mask[index]) return
            mask[index] = false
            queue[count++] = index
        }
        add(start)
        var left = width
        var right = 0
        var top = height
        var bottom = 0
        while (position < count) {
            val pixel = queue[position++]
            val x = pixel % width
            val y = pixel / width
            left = minOf(left, x); right = maxOf(right, x + 1)
            top = minOf(top, y); bottom = maxOf(bottom, y + 1)
            if (x > 0) add(pixel - 1)
            if (x + 1 < width) add(pixel + 1)
            if (y > 0) add(pixel - width)
            if (y + 1 < height) add(pixel + width)
        }
        return PageText.Box(left, top, right, bottom) to count
    }

    companion object {
        fun load(file: File, width: Int, height: Int): ImprovedPageLayout? {
            var sample = 1
            while (maxOf(width, height) / sample > 1100) sample *= 2
            val bitmap = BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply {
                inSampleSize = sample
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }) ?: return null
            return try {
                val pixels = IntArray(bitmap.width * bitmap.height)
                bitmap.getPixels(pixels, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
                ImprovedPageLayout(width, height, bitmap.width, bitmap.height, pixels)
            } finally {
                bitmap.recycle()
            }
        }

        fun recoveryAreas(width: Int, height: Int, lines: List<PageText.Piece>): List<PageText.Box> {
            if (lines.isEmpty() || height > width * 2.15) {
                val count = if (height > width * 3.7) 4 else if (height > width * 2.15) 3 else 2
                val overlap = height / 22
                return (0 until count).map {
                    PageText.Box(0, maxOf(0, height * it / count - overlap), width, minOf(height, height * (it + 1) / count + overlap))
                }
            }
            val candidates = lines.filter {
                it.confidence in 0f..0.57f || minOf(it.box.width, it.box.height) < maxOf(width, height) * 0.006
            }.sortedBy { it.confidence.takeIf { number -> number >= 0 } ?: 1f }
            val areas = mutableListOf<PageText.Box>()
            for (line in candidates) {
                val box = line.box
                val dx = maxOf(width / 16, box.width / 2)
                val dy = maxOf(height / 22, box.height / 2)
                val area = PageText.Box(maxOf(0, box.left - dx), maxOf(0, box.top - dy),
                    minOf(width, box.right + dx), minOf(height, box.bottom + dy))
                if (areas.none { PageText.overlaps(it, area) }) areas.add(area)
                if (areas.size == 3) break
            }
            return areas
        }
    }
}
