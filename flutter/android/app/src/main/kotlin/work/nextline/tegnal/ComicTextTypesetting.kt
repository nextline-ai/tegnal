package work.nextline.tegnal

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * Where each translation goes on a page read by the comic text models (`ComicTextTypesetting` on
 * iOS). The detector's text mask marks the lettering's own pixels, so:
 * - the lettering is painted out pixel by pixel (a patch filled from its edge inwards), not covered
 *   with a box;
 * - the paper around it, flooded outwards, finds the balloon, and the label takes the balloon's
 *   inside;
 * - the paper and ink colours come from the page;
 * - the original character size caps the translation's;
 * - lettering on the art (no balloon closes around it) is outlined so it reads on the drawing.
 *
 * Uses no Android types, so JVM tests run it on sample pages.
 */
object ComicTextTypesetting {
    /** Mask values above this are lettering; above [INK_THRESHOLD] sure enough to take the ink colour from. */
    const val MASK_THRESHOLD = 0.3f
    const val INK_THRESHOLD = 0.7f

    /** Pages are measured at most this many pixels a side. */
    const val ANALYSIS_SIDE = 1600

    /**
     * A page detected in tiles is measured with its short side at most [ANALYSIS_SIDE] and at most this many pixels
     * in all, rather than its long side: a webtoon strip would otherwise shrink to a ribbon.
     */
    const val TILED_ANALYSIS_PIXELS = 4_000_000

    /**
     * The size a [width] × [height] page is measured at: its long side at most [side], or for a page detected in
     * tiles its short side at most [side] and at most [TILED_ANALYSIS_PIXELS] in all.
     */
    fun analysisSize(width: Int, height: Int, tiled: Boolean, side: Int = ANALYSIS_SIDE): Pair<Int, Int> {
        val w = max(1, width).toDouble()
        val h = max(1, height).toDouble()
        val scale = if (tiled) minOf(1.0, side / min(w, h), sqrt(TILED_ANALYSIS_PIXELS / (w * h))) else min(1.0, side / max(w, h))
        return max(1, (w * scale).roundToInt()) to max(1, (h * scale).roundToInt())
    }

    /** Two colours this close in every channel are the same paper. */
    private const val SAME_COLOR = 40

    /** A page's colours as 0xRRGGBB, [width] × [height]. */
    class Page(val width: Int, val height: Int, val rgb: IntArray) {
        companion object {
            /** [argb] at [width] × [height], shrunk to at most [side] pixels a side by averaging. */
            fun of(argb: IntArray, width: Int, height: Int, side: Int = ANALYSIS_SIDE): Page =
                of(argb, width, height, analysisSize(width, height, tiled = false, side = side))

            /** [argb] at [width] × [height], shrunk to [size] by averaging. */
            fun of(argb: IntArray, width: Int, height: Int, size: Pair<Int, Int>): Page {
                val (w, h) = size
                if (w == width && h == height) return Page(w, h, IntArray(w * h) { argb[it] and 0xffffff })
                val out = IntArray(w * h)
                for (y in 0 until h) {
                    val sy0 = y * height / h
                    val sy1 = max(sy0 + 1, (y + 1) * height / h)
                    for (x in 0 until w) {
                        val sx0 = x * width / w
                        val sx1 = max(sx0 + 1, (x + 1) * width / w)
                        var r = 0L; var g = 0L; var b = 0L; var n = 0
                        for (sy in sy0 until sy1) for (sx in sx0 until sx1) {
                            val c = argb[sy * width + sx]
                            r += (c shr 16) and 255; g += (c shr 8) and 255; b += c and 255; n++
                        }
                        out[y * w + x] = ((r / n).toInt() shl 16) or ((g / n).toInt() shl 8) or (b / n).toInt()
                    }
                }
                return Page(w, h, out)
            }
        }
    }

    /** A normalized rectangle with a top-left origin. */
    data class Area(val left: Double, val top: Double, val width: Double, val height: Double)

    /**
     * Where one block's translation goes. [patch] holds the page with the lettering painted out over
     * [erase], as ARGB pixels [patchWidth] × [patchHeight], transparent outside the lettering.
     * Colours are 0xRRGGBB; [characterHeight] is a share of the page's height.
     */
    class Layout(
        val label: Area,
        val erase: Area,
        val patch: IntArray?,
        val patchWidth: Int,
        val patchHeight: Int,
        val paper: Int,
        val ink: Int?,
        val enclosed: Boolean,
        val characterHeight: Double,
    )

    /** The detector's mask [side × side] for the page drawn at [drawnWidth] × [drawnHeight], at the page's size. */
    fun mask(values: FloatArray, side: Int, drawnWidth: Double, drawnHeight: Double, width: Int, height: Int): FloatArray {
        val result = FloatArray(max(0, width * height))
        if (values.size < side * side || width <= 0 || height <= 0) return result
        val sx = drawnWidth / width
        val sy = drawnHeight / height
        for (y in 0 until height) {
            val fy = max(0.0, (y + 0.5) * sy - 0.5)
            val y0 = min(side - 1, fy.toInt()); val y1 = min(side - 1, y0 + 1); val wy = (fy - y0).toFloat()
            for (x in 0 until width) {
                val fx = max(0.0, (x + 0.5) * sx - 0.5)
                val x0 = min(side - 1, fx.toInt()); val x1 = min(side - 1, x0 + 1); val wx = (fx - x0).toFloat()
                val top = values[y0 * side + x0] * (1 - wx) + values[y0 * side + x1] * wx
                val bottom = values[y1 * side + x0] * (1 - wx) + values[y1 * side + x1] * wx
                result[y * width + x] = top * (1 - wy) + bottom * wy
            }
        }
        return result
    }

    /**
     * One tile's mask [side × side] (the tile drawn at [drawnWidth] × [drawnHeight]) laid onto the page's [width] ×
     * [height] [mask] where the tile lies ([area], normalized). Where tiles overlap the stronger value stays, so
     * lettering one tile's edge cut comes whole from the tile that holds it.
     */
    fun stamp(values: FloatArray, side: Int, drawnWidth: Double, drawnHeight: Double, area: Area, mask: FloatArray, width: Int, height: Int) {
        if (values.size < side * side || mask.size < width * height || drawnWidth < 1 || drawnHeight < 1) return
        val left = area.left * width
        val top = area.top * height
        val across = area.width * width
        val down = area.height * height
        if (across <= 0 || down <= 0) return
        val sx = drawnWidth / across
        val sy = drawnHeight / down
        val lastX = min(side, drawnWidth.toInt()) - 1
        val lastY = min(side, drawnHeight.toInt()) - 1
        for (y in max(0, kotlin.math.floor(top).toInt()) until min(height, ceil(top + down).toInt())) {
            val fy = min(lastY.toDouble(), max(0.0, (y + 0.5 - top) * sy - 0.5))
            val y0 = fy.toInt(); val y1 = min(lastY, y0 + 1); val wy = (fy - y0).toFloat()
            for (x in max(0, kotlin.math.floor(left).toInt()) until min(width, ceil(left + across).toInt())) {
                val fx = min(lastX.toDouble(), max(0.0, (x + 0.5 - left) * sx - 0.5))
                val x0 = fx.toInt(); val x1 = min(lastX, x0 + 1); val wx = (fx - x0).toFloat()
                val upper = values[y0 * side + x0] * (1 - wx) + values[y0 * side + x1] * wx
                val lower = values[y1 * side + x0] * (1 - wx) + values[y1 * side + x1] * wx
                val value = upper * (1 - wy) + lower * wy
                if (value > mask[y * width + x]) mask[y * width + x] = value
            }
        }
    }

    /** One block's layout. [box] is normalized (top-left origin); [columns] is how many columns or lines the lettering runs over. */
    fun layout(box: Area, page: Page, mask: FloatArray, vertical: Boolean, columns: Int): Layout? {
        val pw = page.width; val ph = page.height
        val x0 = box.left * pw; val y0 = box.top * ph
        val x1 = (box.left + box.width) * pw; val y1 = (box.top + box.height) * ph
        val bw = x1 - x0; val bh = y1 - y0
        if (bw < 2 || bh < 2) return null
        // The window the balloon is looked for in.
        val grow = max(bw, bh) * 1.6
        val l = max(0, (x0 - grow).toInt()); val t = max(0, (y0 - grow).toInt())
        val r = min(pw, ceil(x1 + grow).toInt()); val b = min(ph, ceil(y1 + grow).toInt())
        val w = r - l; val h = b - t
        if (w <= 2 || h <= 2) return null
        fun at(x: Int, y: Int) = (t + y) * pw + l + x
        // This block's lettering: the mask inside its box, grown a little.
        val ix0 = max(0, (x0 - bw * 0.08).toInt() - l); val iy0 = max(0, (y0 - bh * 0.08).toInt() - t)
        val ix1 = min(w, (x1 + bw * 0.08).toInt() - l); val iy1 = min(h, (y1 + bh * 0.08).toInt() - t)
        if (ix1 <= ix0 || iy1 <= iy0) return null
        val text = BooleanArray(w * h)
        val inkSamples = ArrayList<Int>()
        for (y in iy0 until iy1) for (x in ix0 until ix1) {
            val value = mask[at(x, y)]
            if (value <= MASK_THRESHOLD) continue
            text[y * w + x] = true
            if (value > INK_THRESHOLD) inkSamples.add(page.rgb[at(x, y)])
        }
        val stroke = max(2, (min(bw, bh) * 0.03).roundToInt())
        val erase = dilate(text, w, h, stroke)
        // Paper: what surrounds the lettering inside the box.
        val paperSamples = ArrayList<Int>()
        for (y in iy0 until iy1) for (x in ix0 until ix1) if (!erase[y * w + x]) paperSamples.add(page.rgb[at(x, y)])
        val paper = median(paperSamples) ?: return null
        val flat = paperSamples.count { difference(it, paper) < SAME_COLOR } > paperSamples.size * 0.8
        val ink = inkColor(inkSamples, paper)
        val marks = erase.indices.filter { erase[it] }
        // The balloon around this lettering: paper-coloured pixels and the lettering itself. Only
        // the pixels around the lettering's own centre count (`labelAround`), so a balloon much
        // larger than its text, or two balloons drawn into one, still gets a label where the
        // lettering was, inside its own part of the outline.
        val open = BooleanArray(w * h) { erase[it] || difference(page.rgb[at(it % w, it / w)], paper) < SAME_COLOR }
        var enclosed = false
        var label: DoubleArray? = null // left, top, width, height in page pixels
        if (flat) {
            val margin = max(bw, bh) * 0.5
            val frame = intArrayOf(
                max(0, (x0 - margin).toInt() - l), max(0, (y0 - margin).toInt() - t),
                min(w, ceil(x1 + margin).toInt() - l), min(h, ceil(y1 + margin).toInt() - t),
            )
            val best = labelAround(open, w, ((x0 + x1) / 2).toInt() - l, ((y0 + y1) / 2).toInt() - t, frame)
            if (best != null && best[2] > bw * 0.5 && best[3] > min(bw, bh) * 0.5) {
                val pad = stroke.toDouble()
                label = doubleArrayOf(best[0] + pad + l, best[1] + pad + t, max(1.0, best[2] - pad * 2), max(1.0, best[3] - pad * 2))
                enclosed = true
            }
        }
        if (!enclosed) {
            // Lettering on the art: the label keeps the block's area and centre but runs wider,
            // since translations run across.
            val side = sqrt(bw * bh)
            val lw = max(bw, side * 1.25); val lh = max(bh * 0.7, side * 0.8)
            val mx = (x0 + x1) / 2; val my = (y0 + y1) / 2
            val left = max(0.0, mx - lw / 2); val top = max(0.0, my - lh / 2)
            label = doubleArrayOf(left, top, min(pw.toDouble(), mx + lw / 2) - left, min(ph.toDouble(), my + lh / 2) - top)
        }
        // Paint out the lettering and keep that part of the page as the patch.
        var el = w; var et = h; var er = 0; var eb = 0
        for (index in marks) {
            val x = index % w; val y = index / w
            el = min(el, x); et = min(et, y); er = max(er, x + 1); eb = max(eb, y + 1)
        }
        val patch = if (marks.isEmpty()) null else paint(page, erase, l, t, w, h, el, et, er - el, eb - et)
        val character = if (vertical) bw / max(1, columns) else bh / max(1, columns)
        fun normalized(left: Double, top: Double, width: Double, height: Double) = Area(left / pw, top / ph, width / pw, height / ph)
        val eraseArea = if (marks.isEmpty()) normalized(x0, y0, bw, bh)
        else normalized((el + l).toDouble(), (et + t).toDouble(), (er - el).toDouble(), (eb - et).toDouble())
        val chosen = label!!
        return Layout(
            label = normalized(chosen[0], chosen[1], chosen[2], chosen[3]),
            erase = eraseArea,
            patch = patch,
            patchWidth = if (patch == null) 0 else er - el,
            patchHeight = if (patch == null) 0 else eb - et,
            paper = paper,
            ink = ink,
            enclosed = enclosed,
            characterHeight = min(character, bh) / ph,
        )
    }

    /**
     * The widest rectangle of [open] pixels around ([cx], [cy]) inside [frame] (left, top, right,
     * bottom): each row's run of open pixels through `cx`, over the band of rows that have one
     * without a break, trimmed where the balloon narrows. Left, top, width, height, or null.
     */
    private fun labelAround(open: BooleanArray, width: Int, cx: Int, cy: Int, frame: IntArray): DoubleArray? {
        val fl = frame[0]; val ft = frame[1]; val fr = frame[2]; val fb = frame[3]
        if (cx !in fl until fr || cy !in ft until fb) return null
        fun run(y: Int): IntArray? {
            val row = y * width
            if (!open[row + cx]) return null
            var left = cx; var right = cx + 1
            while (left > fl && open[row + left - 1]) left--
            while (right < fr && open[row + right]) right++
            return intArrayOf(left, right)
        }
        if (run(cy) == null) return null
        var top = cy; var bottom = cy + 1
        while (top > ft && run(top - 1) != null) top--
        while (bottom < fb && run(bottom) != null) bottom++
        val runs = (top until bottom).map { run(it)!! }
        var best: DoubleArray? = null
        var bestScore = -1.0
        for (inset in doubleArrayOf(0.0, 0.06, 0.12, 0.2, 0.28, 0.36)) {
            val low = ((bottom - top) * inset).toInt(); val high = (bottom - top) - ((bottom - top) * inset).toInt()
            if (high - low < 2) continue
            var left = 0; var right = Int.MAX_VALUE
            for (index in low until high) { left = max(left, runs[index][0]); right = min(right, runs[index][1]) }
            if (right - left <= 4) continue
            val score = (right - left) * sqrt((high - low).toDouble())
            if (score > bestScore) {
                bestScore = score
                best = doubleArrayOf(left.toDouble(), (top + low).toDouble(), (right - left).toDouble(), (high - low).toDouble())
            }
        }
        return best
    }

    /** The patch: erased pixels filled from the edge inwards with the mean of their known neighbours, transparent elsewhere. */
    private fun paint(page: Page, erase: BooleanArray, l: Int, t: Int, w: Int, h: Int, ax: Int, ay: Int, aw: Int, ah: Int): IntArray {
        val red = FloatArray(w * h); val green = FloatArray(w * h); val blue = FloatArray(w * h)
        val known = BooleanArray(w * h) { !erase[it] }
        for (y in 0 until h) for (x in 0 until w) {
            val c = page.rgb[(t + y) * page.width + l + x]
            red[y * w + x] = ((c shr 16) and 255).toFloat(); green[y * w + x] = ((c shr 8) and 255).toFloat(); blue[y * w + x] = (c and 255).toFloat()
        }
        var frontier = erase.indices.filter { erase[it] && neighbours(it, w, h).any { n -> known[n] } }
        while (frontier.isNotEmpty()) {
            val filled = ArrayList<FloatArray>()
            val indices = ArrayList<Int>()
            for (index in frontier) {
                if (known[index]) continue
                var r = 0f; var g = 0f; var b = 0f; var n = 0f
                for (neighbour in neighbours(index, w, h)) if (known[neighbour]) {
                    r += red[neighbour]; g += green[neighbour]; b += blue[neighbour]; n += 1
                }
                if (n > 0) { indices.add(index); filled.add(floatArrayOf(r / n, g / n, b / n)) }
            }
            if (indices.isEmpty()) break
            indices.forEachIndexed { i, index ->
                red[index] = filled[i][0]; green[index] = filled[i][1]; blue[index] = filled[i][2]
                known[index] = true
            }
            val next = LinkedHashSet<Int>()
            for (index in indices) for (neighbour in neighbours(index, w, h)) if (!known[neighbour]) next.add(neighbour)
            frontier = next.toList()
        }
        val out = IntArray(aw * ah)
        for (y in 0 until ah) for (x in 0 until aw) {
            val index = (ay + y) * w + ax + x
            if (!erase[index]) continue
            fun channel(value: Float) = value.roundToInt().coerceIn(0, 255)
            out[y * aw + x] = (0xff shl 24) or (channel(red[index]) shl 16) or (channel(green[index]) shl 8) or channel(blue[index])
        }
        return out
    }

    private fun neighbours(index: Int, w: Int, h: Int): IntArray {
        val x = index % w; val y = index / w
        val result = IntArray(4); var n = 0
        if (x > 0) result[n++] = index - 1
        if (x + 1 < w) result[n++] = index + 1
        if (y > 0) result[n++] = index - w
        if (y + 1 < h) result[n++] = index + w
        return result.copyOf(n)
    }

    /** A square max filter: every pixel within [radius] of lettering is lettering. */
    fun dilate(input: BooleanArray, width: Int, height: Int, radius: Int): BooleanArray {
        val across = BooleanArray(input.size)
        for (y in 0 until height) {
            var last = Int.MIN_VALUE / 2
            for (x in 0 until width) { if (input[y * width + x]) last = x; if (x - last <= radius) across[y * width + x] = true }
            last = Int.MAX_VALUE / 2
            for (x in width - 1 downTo 0) { if (input[y * width + x]) last = x; if (last - x <= radius) across[y * width + x] = true }
        }
        val result = BooleanArray(input.size)
        for (x in 0 until width) {
            var last = Int.MIN_VALUE / 2
            for (y in 0 until height) { if (across[y * width + x]) last = y; if (y - last <= radius) result[y * width + x] = true }
            last = Int.MAX_VALUE / 2
            for (y in height - 1 downTo 0) { if (across[y * width + x]) last = y; if (last - y <= radius) result[y * width + x] = true }
        }
        return result
    }

    fun median(samples: List<Int>): Int? {
        if (samples.isEmpty()) return null
        fun channel(shift: Int) = samples.map { (it shr shift) and 255 }.sorted()[samples.size / 2]
        return (channel(16) shl 16) or (channel(8) shl 8) or channel(0)
    }

    /**
     * The lettering's own colour. A plain median takes in the strokes' soft edges and, on a page read
     * shrunk, thin strokes blended with the paper, so black comes out grey and red comes out pink.
     * The quarter of [samples] furthest from the paper gives the strokes' core, and that is carried on
     * away from the paper to the edge of the colour range (at most four times as far): the paper's
     * share taken back out of the blend (`ComicTextTypesetting.inkColor` on iOS).
     */
    fun inkColor(samples: List<Int>, paper: Int): Int? {
        if (samples.isEmpty()) return null
        val furthest = samples.sortedByDescending { difference(it, paper) }
        val core = median(furthest.take(max(1, furthest.size / 4))) ?: return null
        val from = intArrayOf((paper shr 16) and 255, (paper shr 8) and 255, paper and 255)
        val step = intArrayOf(((core shr 16) and 255) - from[0], ((core shr 8) and 255) - from[1], (core and 255) - from[2])
        if (step.maxOf { abs(it) } < SAME_COLOR) return core
        var scale = 4.0
        for (i in 0..2) {
            if (step[i] > 0) scale = min(scale, (255 - from[i]).toDouble() / step[i])
            else if (step[i] < 0) scale = min(scale, from[i].toDouble() / -step[i])
        }
        val c = IntArray(3) { (from[it] + step[it] * scale).roundToInt().coerceIn(0, 255) }
        return (c[0] shl 16) or (c[1] shl 8) or c[2]
    }

    fun difference(a: Int, b: Int) = max(
        abs(((a shr 16) and 255) - ((b shr 16) and 255)),
        max(abs(((a shr 8) and 255) - ((b shr 8) and 255)), abs((a and 255) - (b and 255))),
    )
}
