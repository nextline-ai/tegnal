package work.nextline.tegnal

/**
 * The geometry of a page's text for image translation: how a page is cut into pieces the
 * recognizer reads well, how recognized lines become balloons, and which pieces are junk. It uses
 * no Android types, so JVM unit tests check it with boxes modelled on ML Kit's output.
 */
object PageText {
    const val JAPANESE = "ja"
    const val CHINESE = "zh"
    const val KOREAN = "ko"

    /** A box in pixels, as `android.graphics.Rect`: right and bottom are exclusive. */
    data class Box(val left: Int, val top: Int, val right: Int, val bottom: Int) {
        val width get() = right - left
        val height get() = bottom - top
        val centerX get() = (left + right) / 2
        val centerY get() = (top + bottom) / 2
        val area get() = width.toLong() * height
        fun union(other: Box) = Box(minOf(left, other.left), minOf(top, other.top), maxOf(right, other.right), maxOf(bottom, other.bottom))
    }

    /**
     * One recognized line or balloon with the language it is written in, and its words when it is
     * one line. [vertical] is kept apart from the box, as a balloon of many short columns can be
     * wider than it is tall. [confidence] is ML Kit's, or below zero when it gave none.
     */
    class Piece(
        val box: Box,
        val text: String,
        val language: String,
        val lines: Int,
        val words: List<Pair<Box, String>> = emptyList(),
        val confidence: Float = -1f,
        val vertical: Boolean = cjk(language) && box.height > box.width * 1.6,
    ) {
        /** Moved from a tile's decoded pixels into the page's: [scale] page pixels per decoded one. */
        fun placed(left: Int, top: Int, scale: Double): Piece {
            fun move(box: Box) = Box(
                left + (box.left * scale).toInt(),
                top + (box.top * scale).toInt(),
                left + Math.ceil(box.right * scale).toInt(),
                top + Math.ceil(box.bottom * scale).toInt(),
            )
            return Piece(move(box), text, language, lines, words.map { (box, text) -> move(box) to text }, confidence, vertical)
        }
    }

    fun cjk(language: String) = language == JAPANESE || language == CHINESE

    /** Whether a piece reads in vertical columns, as Japanese and Chinese balloons often do. */
    fun columns(piece: Piece) = piece.vertical

    private val effects = setOf(
        "すり", "すりっ", "するっ", "するする", "ぎゅ", "ぎゅっ", "きゅっ", "ぎゅう",
        "ぽ", "ぽん", "ぽんっ", "とん", "とんっ", "どき", "どきっ", "どきどき",
        "ずばっ", "ずどっ", "ずっどっ", "すりん", "ぎゅっく", "煮っぽ",
        "ばた", "ばたっ", "ばたばた", "どん", "どんっ", "ばっ", "ぱっ", "ざっ",
        "しゅる", "しゅるる", "しゅるるっ", "ぺたっ", "ぱたっ",
        "bang", "thud", "wham", "click", "clack", "swoosh", "whoosh", "rustle",
        "쓱", "슥", "꾹", "쿵", "쾅", "탁", "철컥", "두근", "두근두근",
    )

    /** Lettering of one to three letters: outside a balloon, nearly always a hand-drawn effect. */
    fun shortLettering(piece: Piece): Boolean = piece.text.count(Char::isLetter) in 1..3

    fun familiarEffect(piece: Piece): Boolean {
        val text = java.text.Normalizer.normalize(piece.text, java.text.Normalizer.Form.NFKC)
            .lowercase(java.util.Locale.ROOT).filter(Char::isLetter).map { if (it in 'ァ'..'ヶ') it - 0x60 else it }
            .joinToString("").replace("ー", "")
        if (text in effects || (text.endsWith("ろ") || text.endsWith("口")) && text.dropLast(1) in effects) return true
        return piece.box.height > piece.box.width && text.length in 1..2 &&
            text.all { it in 'ぁ'..'ゖ' } && piece.text.count(Char::isDigit) >= 2
    }

    /**
     * A column of one or two characters is about square, so its box cannot tell which way it
     * reads; it joins a balloon of either kind, as the last short column of a vertical balloon.
     */
    private fun square(piece: Piece) = cjk(piece.language) && !piece.vertical &&
        piece.text.count(Char::isLetter) <= 2 && piece.box.width <= piece.box.height * 1.6

    /** A piece's line height, or column width for vertical text. */
    private fun unit(piece: Piece, vertical: Boolean = columns(piece)) =
        (if (vertical) piece.box.width else piece.box.height).toDouble() / maxOf(1, piece.lines)

    /**
     * A recognized line can run across two balloons that sit side by side. A line breaks where
     * the gap between its words is wider than a word is tall, or where the next word sits
     * higher or lower by half its height; each piece is one line of one balloon.
     */
    fun segments(box: Box, text: String, elements: List<Pair<Box, String>>, language: String, confidence: Float = -1f): List<Piece> {
        val vertical = cjk(language) && box.height > box.width * 1.6
        val sorted = elements.sortedBy { if (vertical) it.first.top else it.first.left }
        if (sorted.isEmpty()) return listOf(Piece(box, text.trim(), language, 1, listOf(box to text.trim()), confidence))
        val groups = mutableListOf(mutableListOf(sorted[0]))
        for (element in sorted.drop(1)) {
            val previous = groups.last().last().first
            val next = element.first
            // Word size, not the line's box, which grows when the line wanders across balloons.
            val thickness = if (vertical) minOf(previous.width, next.width) else minOf(previous.height, next.height)
            val gap = if (vertical) next.top - previous.bottom else next.left - previous.right
            val drift = if (vertical) Math.abs(next.centerX - previous.centerX) else Math.abs(next.centerY - previous.centerY)
            if (gap > thickness || drift > thickness / 2) groups.add(mutableListOf(element)) else groups.last().add(element)
        }
        return groups.map { group -> line(group.map { it.first to it.second.trim() }, language, confidence) }
    }

    private fun line(words: List<Pair<Box, String>>, language: String, confidence: Float = -1f): Piece {
        var union = words[0].first
        for ((box, _) in words) union = union.union(box)
        return Piece(union, words.joinToString(if (cjk(language)) "" else " ") { it.second }, language, 1, words, confidence)
    }

    /**
     * Two balloons side by side can share a line whose word gap looks like any other. Such a
     * line breaks between words that stack with different lines above or below it: the left
     * words continue one balloon and the right words another.
     */
    fun separate(pieces: List<Piece>): List<Piece> = pieces.flatMap { piece ->
        if (piece.words.size < 2 || columns(piece)) return@flatMap listOf(piece)
        val others = pieces.filter { it !== piece && it.language == piece.language && !columns(it) }
        fun stacked(word: Box): Set<Piece> = others.filter { other ->
            val gap = maxOf(word.top, other.box.top) - minOf(word.bottom, other.box.bottom)
            val shared = minOf(word.right, other.box.right) - maxOf(word.left, other.box.left)
            gap <= maxOf(word.height, other.box.height) * 0.6 && shared >= minOf(word.width, other.box.width) * 0.5
        }.toSet()
        val groups = mutableListOf(mutableListOf(piece.words[0]))
        var previous = stacked(piece.words[0].first)
        for (word in piece.words.drop(1)) {
            val current = stacked(word.first)
            if (previous.isNotEmpty() && current.isNotEmpty() && previous.intersect(current).isEmpty()) groups.add(mutableListOf(word)) else groups.last().add(word)
            if (current.isNotEmpty()) previous = current
        }
        if (groups.size == 1) listOf(piece) else groups.map { line(it, piece.language, piece.confidence) }
    }

    /**
     * Hand-lettered balloons often come back one line per block. Pieces of one language that sit
     * line after line, close and overlapping along the line, are one balloon: they are translated
     * as one sentence under one label. Balloons side by side do not overlap that way and stay apart.
     */
    fun balloons(pieces: List<Piece>, tight: Boolean = false): List<Piece> {
        val gapLimit = if (tight) 0.45 else 0.6
        val parent = IntArray(pieces.size) { it }
        fun root(i: Int): Int {
            var r = i
            while (parent[r] != r) r = parent[r]
            return r
        }
        for (i in pieces.indices) for (j in i + 1 until pieces.size) {
            val a = pieces[i]
            val b = pieces[j]
            if (a.language != b.language) continue
            val vertical = when {
                columns(a) == columns(b) -> columns(a)
                square(a) -> columns(b)
                square(b) -> columns(a)
                else -> continue
            }
            // Lines of one balloon share a size, follow each other closely and overlap along the
            // line for at least half of the shorter one.
            val unit = maxOf(unit(a, vertical), unit(b, vertical))
            if (minOf(unit(a, vertical), unit(b, vertical)) * 2.2 < unit) continue
            val joins = if (vertical) {
                val gap = maxOf(a.box.left, b.box.left) - minOf(a.box.right, b.box.right)
                val shared = minOf(a.box.bottom, b.box.bottom) - maxOf(a.box.top, b.box.top)
                gap <= unit * gapLimit && shared >= minOf(a.box.height, b.box.height) * 0.5
            } else {
                val gap = maxOf(a.box.top, b.box.top) - minOf(a.box.bottom, b.box.bottom)
                val shared = minOf(a.box.right, b.box.right) - maxOf(a.box.left, b.box.left)
                gap <= unit * gapLimit && shared >= minOf(a.box.width, b.box.width) * 0.5
            }
            if (joins) parent[root(j)] = root(i)
        }
        return pieces.indices.groupBy(::root).values.map { members ->
            val group = members.map { pieces[it] }
            if (group.size == 1) return@map group[0]
            // Square columns go either way; the others say how the balloon reads.
            val shaped = group.filterNot(::square)
            val vertical = shaped.count(::columns) * 2 > shaped.size
            // Vertical columns read right to left; lines read top to bottom.
            val ordered = if (vertical) group.sortedByDescending { it.box.right } else group.sortedBy { it.box.top }
            val language = group[0].language
            val separator = if (cjk(language)) "" else " "
            var box = ordered[0].box
            for (piece in ordered) box = box.union(piece.box)
            val confidence = group.maxOf { it.confidence }
            Piece(box, ordered.joinToString(separator) { it.text }, language, ordered.sumOf { it.lines }, confidence = confidence, vertical = vertical)
        }
    }

    /** Below this ML Kit confidence, a balloon of one or two letters is taken for a mark in the art. */
    const val JUNK_CONFIDENCE = 0.4f

    /** Whether a line has text at all; punctuation alone, such as "!?" or "……", is not read. */
    private fun lettered(piece: Piece) = piece.text.isNotBlank() && piece.text.any(Char::isLetter)

    /**
     * Whether a whole balloon is worth translating. Line art and screentone come back as a lone
     * Latin letter ("l", "Z") or as a letter or two ML Kit is unsure of; a lone kana, Han or Hangul
     * character is a word ("え", "嘘", "응") and stays unless ML Kit doubts it.
     */
    fun keep(piece: Piece): Boolean {
        val letters = piece.text.count(Char::isLetter)
        if (letters == 0) return false
        if (letters == 1 && !cjk(piece.language) && piece.language != KOREAN) return false
        if (letters <= 2 && piece.confidence >= 0 && piece.confidence < JUNK_CONFIDENCE) return false
        return true
    }

    /** The recognized pieces of a page as balloons worth translating. */
    fun layout(pieces: List<Piece>, tight: Boolean = false, keepUncertain: Boolean = false): List<Piece> {
        val groups = balloons(separate(pieces).filter(::lettered), tight)
        return if (keepUncertain) groups else groups.filter(::keep)
    }

    /** Whether two boxes share at least a third of the smaller one. */
    fun overlaps(a: Box, b: Box): Boolean {
        val width = minOf(a.right, b.right) - maxOf(a.left, b.left)
        val height = minOf(a.bottom, b.bottom) - maxOf(a.top, b.top)
        if (width <= 0 || height <= 0) return false
        val smaller = minOf(a.area, b.area)
        return smaller > 0 && width.toLong() * height * 3 >= smaller
    }

    /** Whole-page balloons survive incomplete cropped readings and text removed by the noise filter. */
    fun reconcileBalloons(original: List<Piece>, refined: List<Piece>, enclosed: Set<Piece>): List<Piece> {
        fun sharedArea(first: Box, second: Box): Long {
            val width = (minOf(first.right, second.right) - maxOf(first.left, second.left)).coerceAtLeast(0)
            val height = (minOf(first.bottom, second.bottom) - maxOf(first.top, second.top)).coerceAtLeast(0)
            return width.toLong() * height
        }
        fun matches(first: Box, second: Box): Boolean {
            val smaller = minOf(first.area, second.area)
            return smaller > 0 && sharedArea(first, second) >= smaller * 0.35
        }

        val replaced = mutableSetOf<Int>()
        val additions = mutableListOf<Piece>()
        for (candidate in refined) {
            val hits = original.indices.filter { matches(original[it].box, candidate.box) }
            if (hits.any(replaced::contains) || additions.any { matches(it.box, candidate.box) }) continue
            if (hits.isNotEmpty()) {
                val letters = candidate.text.filter(Char::isLetter)
                val originalLetters = hits.map { original[it].text.filter(Char::isLetter) }
                val sameReading = originalLetters == listOf(letters)
                val coversOriginal = hits.all { sharedArea(original[it].box, candidate.box) >= original[it].box.area * 0.78 }
                if (hits.size > 1 && candidate !in enclosed ||
                    !sameReading && (!coversOriginal || letters.length * 10 < originalLetters.sumOf { it.length } * 9)) continue
                replaced.addAll(hits)
            }
            additions.add(candidate)
        }
        return original.filterIndexed { index, _ -> index !in replaced } + additions
    }

    /** A short CJK column can be classified as horizontal even inside a vertical utterance. */
    fun joinAlignedColumns(balloons: List<Piece>, separated: (Box, Box) -> Boolean): List<Piece> {
        fun canJoin(right: Piece, left: Piece): Boolean {
            val a = right.box
            val b = left.box
            val width = minOf(a.width, b.width)
            val gap = a.left - b.right
            val sharedHeight = minOf(a.bottom, b.bottom) - maxOf(a.top, b.top)
            return cjk(right.language) && right.language == left.language && width > 0 &&
                maxOf(a.width, b.width) <= width * 1.8 &&
                (right.vertical || left.vertical || a.height >= a.width * 1.6 || b.height >= b.width * 1.6) &&
                a.height >= a.width * 0.85 && b.height >= b.width * 0.85 &&
                gap >= -width * 0.35 && gap <= width * 0.95 &&
                sharedHeight >= minOf(a.height, b.height) * 0.7 &&
                kotlin.math.abs(a.top - b.top) <= width * 0.8 && !separated(b, a)
        }
        val groups = mutableListOf<MutableList<Piece>>()
        for (balloon in balloons.sortedByDescending { it.box.centerX }) {
            val group = groups.firstOrNull { canJoin(it.last(), balloon) }
            if (group == null) groups.add(mutableListOf(balloon)) else group.add(balloon)
        }
        return groups.map { group ->
            if (group.size == 1) group.first()
            else {
                val box = group.map { it.box }.reduce(Box::union)
                Piece(box, group.joinToString("") { it.text }, group.first().language, group.sumOf { it.lines }, vertical = true)
            }
        }
    }

    /** How a page is read: decoded at 1/[sample] of its size, in [tiles] given in the page's own pixels. */
    class Plan(val sample: Int, val tiles: List<Box>)

    /** The longest side the recognizer is given. */
    const val SIDE = 4096

    /** A strip longer than this many times its width is read in tiles. */
    const val STRIP = 2.5

    /** The most tiles one page is read in; a longer strip is read at a smaller size instead. */
    const val TILE_LIMIT = 24

    /**
     * An ordinary page is read whole, at most [SIDE] pixels on a side. A long strip, such as a
     * vertical-scroll comic, would shrink its letters below what ML Kit reads (16 px for Latin,
     * 24 px for Chinese, Japanese and Korean characters) if read whole, so it is read in tiles
     * about twice as long as they are wide, at full width, each overlapping the next by a quarter
     * (at least 256 decoded pixels) so a line cut by one tile's edge is whole in the next.
     */
    fun plan(width: Int, height: Int): Plan {
        val long = maxOf(width, height)
        val short = minOf(width, height)
        if (short <= 0 || long <= short * STRIP) {
            var sample = 1
            while (long / sample > SIDE) sample *= 2
            return Plan(sample, listOf(Box(0, 0, width, height)))
        }
        var sample = 1
        while (short / sample > SIDE / 2) sample *= 2
        while (true) {
            val across = short / sample
            val tile = (across * 2).coerceIn(1024, SIDE) * sample
            val overlap = maxOf(tile / 4, 256 * sample).coerceAtMost(tile / 2)
            val step = tile - overlap
            val count = if (long <= tile) 1 else 1 + (long - tile + step - 1) / step
            if (count > TILE_LIMIT) {
                sample *= 2
                continue
            }
            val tiles = (0 until count).map { index ->
                val start = if (index == count - 1) maxOf(0, long - tile) else index * step
                val end = minOf(long, start + tile)
                if (height >= width) Box(0, start, width, end) else Box(start, 0, end, height)
            }
            return Plan(sample, tiles)
        }
    }

    /**
     * The pieces read in each tile, already in page pixels, as one page. Where tiles overlap,
     * each line is taken from the tile whose own part holds its centre (tiles part halfway through
     * the overlap), so a line read twice is kept once and a line cut by one tile's edge is taken
     * whole from its neighbour. A piece that still covers one kept from another tile is dropped.
     */
    fun gather(tiles: List<Box>, read: List<List<Piece>>): List<Piece> {
        if (tiles.size <= 1) return read.flatten()
        val vertical = tiles[0].left == tiles[1].left
        fun start(box: Box) = if (vertical) box.top else box.left
        fun end(box: Box) = if (vertical) box.bottom else box.right
        val kept = mutableListOf<Pair<Int, Piece>>()
        tiles.forEachIndexed { index, tile ->
            val from = if (index == 0) Int.MIN_VALUE else (start(tile) + end(tiles[index - 1])) / 2
            val to = if (index == tiles.size - 1) Int.MAX_VALUE else (end(tile) + start(tiles[index + 1])) / 2
            for (piece in read.getOrElse(index) { emptyList() }) {
                val centre = if (vertical) piece.box.centerY else piece.box.centerX
                if (centre < from || centre >= to) continue
                if (kept.any { (other, it) -> other != index && overlaps(it.box, piece.box) }) continue
                kept.add(index to piece)
            }
        }
        return kept.map { it.second }
    }
}
