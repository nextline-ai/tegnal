package work.nextline.tegnal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import kotlin.math.roundToInt
import java.io.File

/**
 * The whole pipeline on the sample pages with the Android model files, through ONNX Runtime for the
 * desktop. The files live in the local, git-ignored docs/ocr/model folder; without them this test
 * is skipped.
 */
class ComicTextReaderTest {
    // The nearest docs/ocr/model that holds the samples: a worktree's own docs folder may hold only scripts.
    private val root = generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "docs/ocr/model") }
        .firstOrNull { File(it, "samples").isDirectory }

    /**
     * A PNG's ARGB pixels through the desktop's `javax.imageio`, by reflection: unit tests compile
     * against Android's classes, which lack it.
     */
    private fun pixels(file: File): Triple<IntArray, Int, Int> {
        val image = Class.forName("javax.imageio.ImageIO").getMethod("read", File::class.java).invoke(null, file)
        val type = image.javaClass
        val width = type.getMethod("getWidth").invoke(image) as Int
        val height = type.getMethod("getHeight").invoke(image) as Int
        val read = type.getMethod("getRGB", Int::class.java, Int::class.java, Int::class.java, Int::class.java, IntArray::class.java, Int::class.java, Int::class.java)
        return Triple(read.invoke(image, 0, 0, width, height, null, 0, width) as IntArray, width, height)
    }

    /** The Android model files copied to a temporary folder, or the test is skipped. */
    private fun modelFolder(): File {
        val models = root?.let { File(it, "publish/comic-text/android") }
        assumeTrue("The comic text model files are not on this computer.", models != null && File(models, "detector.onnx").isFile)
        val folder = java.nio.file.Files.createTempDirectory("comic-text").toFile()
        for (name in listOf("detector.onnx", "ocr-encoder.onnx", "ocr-decoder.onnx")) File(models!!, name).copyTo(File(folder, name), overwrite = true)
        File(root, "publish/comic-text/vocab.txt").copyTo(File(folder, "vocab.txt"), overwrite = true)
        return folder
    }

    private fun luminance(color: Int) = (((color shr 16) and 255) * 0.213 + ((color shr 8) and 255) * 0.715 + (color and 255) * 0.072) / 255

    /** The coloured sample: three balloons (white, black with white lettering, grey with red), a caption and an effect on the art. */
    @Test fun translationsAreSetWhereTheLetteringWas() {
        val folder = modelFolder()
        try {
            val (argb, width, height) = pixels(File(root, "samples/colors.png"))
            val read = ComicTextReader.readTypeset(argb, width, height, ComicTextReader.models(folder, 3))
            println(read.map { (piece, layout) -> "${piece.text} enclosed=${layout?.enclosed} label=${layout?.label} paper=${layout?.paper?.toString(16)} ink=${layout?.ink?.toString(16)}" })
            assertTrue("${read.size} blocks", read.size == 5)
            val layouts = read.map { it.second!! }
            assertTrue(layouts.all { it.patch != null && it.patchWidth > 0 && it.patch!!.size == it.patchWidth * it.patchHeight })
            // The three balloons and the caption on the even background are set on their paper; the
            // effect drawn over the gradient has no even paper around it.
            val balloons = read.filter { it.second!!.enclosed }
            assertTrue("${balloons.size} on paper", balloons.size == 4)
            for ((piece, layout) in balloons) assertTrue(layout!!.label.width * width > piece.box.width * 1.5)
            assertTrue(balloons.any { luminance(it.second!!.paper) < 0.2 && it.second!!.ink?.let(::luminance)?.let { ink -> ink > 0.8 } == true })
            assertTrue(balloons.any { it.second!!.ink?.let { ink -> (ink shr 16) and 255 > 150 && (ink shr 8) and 255 < 100 } == true })
        } finally {
            ComicTextReader.forget()
            folder.deleteRecursively()
        }
    }

    /** A balloon of the language samples (docs/ocr/model/samples/expected-lang.json): its text and its outline's box. */
    private class Drawn(val text: String, val language: String, val left: Int, val top: Int, val right: Int, val bottom: Int) {
        /** About where the lettering sits inside the outline. */
        val lettering get() = PageText.Box(left + (right - left) * 22 / 100, top + (bottom - top) * 30 / 100, right - (right - left) * 22 / 100, bottom - (bottom - top) * 30 / 100)
    }

    /** ML Kit stands in by the samples' own text: each balloon whose lettering lies in the area comes back as one line. */
    private fun drawnText(balloons: List<Drawn>) = ComicTextReader.BlockText { area, _ ->
        balloons.filter { it.lettering.centerX in area.left until area.right && it.lettering.centerY in area.top until area.bottom }
            .map { PageText.Piece(it.lettering, it.text, it.language, 1) }
    }

    /**
     * English and a mixed page of no known language (`testModelsReadOtherLanguagesBlockByBlock` on iOS): the detector finds
     * every balloon, the two balloons it takes as one block come back as two pieces each set over its own lettering, and on the
     * mixed page the Japanese balloon goes to Manga OCR while the English and Korean ones keep the text recognizer's reading.
     */
    @Test fun otherLanguagesAreReadBlockByBlock() {
        val english = File(root ?: File("."), "samples/lang-en.png")
        assumeTrue("The language samples are not on this computer.", english.isFile)
        val folder = modelFolder()
        try {
            val models = ComicTextReader.models(folder, 3)
            val balloons = listOf(
                Drawn("WAIT FOR ME...", "en", 647, 80, 953, 284), Drawn("I WON'T RUN AWAY AGAIN!", "en", 121, 110, 479, 314),
                Drawn("THAT'S NOT FAIR!", "en", 234, 730, 600, 934), Drawn("ARE YOU REALLY OKAY?", "en", 520, 778, 950, 982),
                Drawn("THAT NIGHT, IN TOKYO", "en", 60, 1420, 490, 1490),
            )
            val (argb, width, height) = pixels(english)
            val read = ComicTextReader.readTypeset(argb, width, height, models, recognizer = ComicTextReader.Recognizer.Known("en"), blockText = drawnText(balloons))
            println(read.map { (piece, layout) -> "${piece.text} ${piece.box} enclosed=${layout?.enclosed}" })
            for (balloon in balloons) assertTrue("${balloon.text} in ${read.map { it.first.text }}", read.count { it.first.text == balloon.text } == 1)
            val left = read.first { it.first.text == "THAT'S NOT FAIR!" }.first.box
            val right = read.first { it.first.text == "ARE YOU REALLY OKAY?" }.first.box
            assertTrue("the joined balloons keep apart: $left $right", left.centerX < right.left && right.centerX > left.right)
            assertTrue(read.all { it.second?.patch != null })

            val mixed = listOf(
                Drawn("どうしてここにいるの？", "ja", 713, 80, 927, 469), Drawn("ARE YOU REALLY OKAY?", "en", 125, 130, 535, 334),
                Drawn("내일 아침 역에서 만나자", "ko", 393, 870, 727, 1092),
            )
            val (page, mixedWidth, mixedHeight) = pixels(File(root, "samples/lang-mixed.png"))
            // The stand-in reads the Japanese balloon as kana, which sends it to Manga OCR: it reads the page itself.
            val stand = drawnText(mixed.map { if (it.language == "ja") Drawn("どうし", "ja", it.left, it.top, it.right, it.bottom) else it })
            val script = ComicTextReader.readTypeset(page, mixedWidth, mixedHeight, models, recognizer = ComicTextReader.Recognizer.Script, blockText = stand)
            println(script.map { it.first.text })
            assertTrue(script.map { it.first.text }.toString(), script.map { it.first.text }.toSet() == mixed.map { it.text }.toSet())
            assertEquals("ja", script.first { it.first.text.startsWith("どう") }.first.language)
        } finally {
            ComicTextReader.forget()
            folder.deleteRecursively()
        }
    }

    /** One sample of docs/ocr/model/samples/expected-strip.json (make_strip_samples.py): its balloons and the ones on a tile edge. */
    private class Strip(val balloons: List<Drawn>, val straddles: List<String>)

    private fun strips(): Map<String, Strip> {
        val text = File(root, "samples/expected-strip.json").readText()
        val quoted = Regex(""""([^"]*)"""")
        val starts = Regex(""""(strip-[a-z]+\.png)": \{""").findAll(text).toList()
        return starts.mapIndexed { index, match ->
            val part = text.substring(match.range.last, if (index + 1 < starts.size) starts[index + 1].range.first else text.length)
            val straddles = Regex(""""straddles": \[(.*?)]""", RegexOption.DOT_MATCHES_ALL).find(part)!!.groupValues[1]
                .let { list -> quoted.findAll(list).map { it.groupValues[1] }.toList() }
            val balloons = Regex("""\{([^{}]*)}""").findAll(part).map { it.groupValues[1] }.filter { "\"text\"" in it }.map { item ->
                val box = Regex(""""box": \[([^\]]*)]""").find(item)!!.groupValues[1].split(",").map { it.trim().toInt() }
                fun field(name: String) = Regex(""""$name": "((?:[^"\\]|\\.)*)"""").find(item)!!.groupValues[1].replace("\\\"", "\"")
                Drawn(field("text"), field("lang"), box[0], box[1], box[2], box[3])
            }.toList()
            match.groupValues[1] to Strip(balloons, straddles)
        }.toMap()
    }

    /**
     * A long strip and a wide page drawn from the samples (`testModelsReadLongPagesInTiles` on iOS): the detector reads them
     * in tiles, every balloon and caption comes back once, the balloon a tile edge runs through comes back whole, and every
     * piece is typeset from the page mask the tiles' masks make. Pages of no known language, read by script (image mode).
     */
    @Test fun longPagesAreReadInTiles() {
        val tall = File(root ?: File("."), "samples/strip-tall.png")
        assumeTrue("The strip samples are not on this computer (make_strip_samples.py).", tall.isFile)
        val folder = modelFolder()
        try {
            val models = ComicTextReader.models(folder, 3)
            val strips = strips()
            assertEquals(setOf("strip-tall.png", "strip-wide.png"), strips.keys)
            for ((name, strip) in strips) {
                val (argb, width, height) = pixels(File(root, "samples/$name"))
                val tiles = ComicTextDecoding.tiles(width, height)
                assertTrue("$name: ${tiles.size} tiles", tiles.size > 1)
                val started = System.nanoTime()
                val detection = ComicTextReader.detect(argb, width, height, models)
                // Kana make the stand-in hand the block to Manga OCR, which reads it from the page.
                val read = ComicTextReader.readTypeset(argb, width, height, models, recognizer = ComicTextReader.Recognizer.Script,
                    detection = detection, blockText = drawnText(strip.balloons))
                println("$name ${width}x$height ${tiles.size} tiles (${(System.nanoTime() - started) / 1_000_000} ms): ${read.map { "${it.first.text} ${it.first.box}" }}")
                fun same(piece: String, balloon: Drawn) = piece == balloon.text || piece == balloon.text.replace("．．．", "…")
                for (balloon in strip.balloons) {
                    assertEquals("$name: ${balloon.text} once in ${read.map { it.first.text }}", 1, read.count { same(it.first.text, balloon) })
                }
                val down = height > width
                assertTrue(name, strip.straddles.isNotEmpty())
                // A piece cut by a tile edge would end at that edge: the balloon read whole reaches past it on both sides.
                val edges = tiles.drop(1).map { if (down) it.top else it.left } + tiles.dropLast(1).map { if (down) it.bottom else it.right }
                for (text in strip.straddles) {
                    val balloon = strip.balloons.first { it.text == text }
                    val box = read.first { same(it.first.text, balloon) }.first.box
                    val (start, end) = if (down) box.top to box.bottom else box.left to box.right
                    val (from, to) = if (down) balloon.top to balloon.bottom else balloon.left to balloon.right
                    val through = edges.filter { it in from..to }
                    assertTrue("$name: a tile edge runs through $text", through.isNotEmpty())
                    for (edge in through) assertTrue("$name: $text on the tile edge $edge comes back whole: $box", start < edge - 8 && end > edge + 8)
                }
                assertTrue("$name: typeset from the page's mask", read.all { it.second?.patch != null })
            }
        } finally {
            ComicTextReader.forget()
            folder.deleteRecursively()
        }
    }

    @Test fun inkColorTakesThePaperBackOutOfSoftStrokes() {
        fun blend(ink: Int, paper: Int, share: Double): Int {
            fun c(shift: Int) = (((ink shr shift) and 255) * share + ((paper shr shift) and 255) * (1 - share)).roundToInt()
            return (c(16) shl 16) or (c(8) shl 8) or c(0)
        }
        // Strokes at most half ink: the cores are grey or pink, the lettering black or red.
        val soft = (2..10).map { blend(0x000000, 0xFFFFFF, it * 0.05) }
        val black = ComicTextTypesetting.inkColor(soft, 0xFFFFFF)!!
        assertTrue(black.toString(16), maxOf((black shr 16) and 255, (black shr 8) and 255, black and 255) <= 8)
        val pink = (2..11).map { blend(0xD2141E, 0xFFFFFF, it * 0.05) }
        val red = ComicTextTypesetting.inkColor(pink, 0xFFFFFF)!!
        assertTrue(red.toString(16), (red shr 16) and 255 > 180 && (red shr 8) and 255 < 40 && red and 255 < 50)
        // White lettering on a dark balloon comes back white; ink like the paper stays as it is.
        val light = ComicTextTypesetting.inkColor(listOf(blend(0xFFFFFF, 0x141418, 0.6), blend(0xFFFFFF, 0x141418, 0.7)), 0x141418)!!
        assertTrue(light.toString(16), minOf((light shr 16) and 255, (light shr 8) and 255, light and 255) >= 245)
        assertEquals(0xFAFAFA, ComicTextTypesetting.inkColor(listOf(0xFAFAFA), 0xFFFFFF))
        assertNull(ComicTextTypesetting.inkColor(emptyList(), 0xFFFFFF))
    }

    /**
     * A grey page with a tall balloon holding one short column, and two balloons drawn into one
     * shape with a column in each part: every label stays inside the part its lettering is in.
     */
    @Test fun labelsStayInsideTallAndFusedBalloons() {
        val w = 600; val h = 800
        val rgb = IntArray(w * h) { 0xDBDBDB }
        val mask = FloatArray(w * h)
        data class Oval(val cx: Int, val cy: Int, val rx: Int, val ry: Int) {
            fun inside(x: Double, y: Double, grow: Int = 0) =
                ((x - cx) / (rx + grow)).let { it * it } + ((y - cy) / (ry + grow)).let { it * it } <= 1.0
        }
        val tall = Oval(470, 400, 75, 340)
        val lobes = listOf(Oval(150, 240, 110, 170), Oval(290, 400, 110, 170))
        val shapes = listOf(tall) + lobes
        for (y in 0 until h) for (x in 0 until w) {
            if (shapes.any { it.inside(x + 0.5, y + 0.5, 6) }) rgb[y * w + x] = 0x000000
        }
        for (y in 0 until h) for (x in 0 until w) {
            if (shapes.any { it.inside(x + 0.5, y + 0.5) }) rgb[y * w + x] = 0xFFFFFF
        }
        // Lettering: two thin columns per block, dark on the paper, marked in the mask.
        fun letter(left: Int, top: Int, right: Int, bottom: Int) {
            for (y in top until bottom) for (x in left until right) {
                val column = (x - left) % 24
                if (column in 4..15 && (y - top) % 26 in 3..21) { rgb[y * w + x] = 0x101010; mask[y * w + x] = 1f }
            }
        }
        val blocks = listOf(
            intArrayOf(448, 120, 496, 300) to tall,
            intArrayOf(126, 150, 174, 330) to lobes[0],
            intArrayOf(266, 330, 314, 510) to lobes[1],
        )
        for ((b, _) in blocks) letter(b[0], b[1], b[2], b[3])
        val page = ComicTextTypesetting.Page(w, h, rgb)
        val labels = blocks.map { (b, oval) ->
            val box = ComicTextTypesetting.Area(b[0] / w.toDouble(), b[1] / h.toDouble(), (b[2] - b[0]) / w.toDouble(), (b[3] - b[1]) / h.toDouble())
            val layout = ComicTextTypesetting.layout(box, page, mask, vertical = true, columns = 2)!!
            assertTrue("enclosed ${b.toList()}", layout.enclosed)
            val l = layout.label.left * w; val t = layout.label.top * h
            val r = l + layout.label.width * w; val bottom = t + layout.label.height * h
            for ((x, y) in listOf(l to t, r to t, l to bottom, r to bottom)) assertTrue("${b.toList()} corner $x,$y", oval.inside(x, y))
            doubleArrayOf(l, t, r, bottom)
        }
        assertTrue("tall label ${labels[0].toList()} wider than its column", labels[0][2] - labels[0][0] > 48 * 1.6)
        val shared = maxOf(0.0, minOf(labels[1][2], labels[2][2]) - maxOf(labels[1][0], labels[2][0])) *
            maxOf(0.0, minOf(labels[1][3], labels[2][3]) - maxOf(labels[1][1], labels[2][1]))
        val smaller = minOf((labels[1][2] - labels[1][0]) * (labels[1][3] - labels[1][1]), (labels[2][2] - labels[2][0]) * (labels[2][3] - labels[2][1]))
        assertTrue("fused labels kept apart", shared < 0.3 * smaller)
    }

    /** The probe page (docs/ocr/model/samples/joined.png): a fused, a tall and a large balloon, all read as balloons. */
    @Test fun modelsSetLabelsInsideFusedTallAndLargeBalloons() {
        val folder = modelFolder()
        try {
            val file = File(root, "samples/joined.png")
            assumeTrue(file.isFile)
            val (argb, width, height) = pixels(file)
            val read = ComicTextReader.readTypeset(argb, width, height, ComicTextReader.models(folder, 3))
            println(read.map { (piece, layout) -> "${piece.text} enclosed=${layout?.enclosed} label=${layout?.label}" })
            assertTrue("${read.size} blocks", read.size >= 3)
            assertTrue(read.all { it.second?.enclosed == true })
        } finally {
            ComicTextReader.forget()
            folder.deleteRecursively()
        }
    }

    @Test fun dilateGrowsLetteringByTheRadius() {
        val input = BooleanArray(81).also { it[40] = true }
        val grown = ComicTextTypesetting.dilate(input, 9, 9, 2)
        assertTrue(grown.count { it } == 25 && grown[20] && grown[60] && !grown[19])
    }

    @Test fun samplePagesReadAsTheReferenceDoes() {
        val folder = modelFolder()
        val expected = Regex("\"(page\\d\\.png)\"\\s*:\\s*\\[(.*?)\\n \\]", RegexOption.DOT_MATCHES_ALL)
            .findAll(File(root, "samples/expected.json").readText())
            .associate { match -> match.groupValues[1] to Regex("\"text\"\\s*:\\s*\"([^\"]*)\"").findAll(match.groupValues[2]).map { it.groupValues[1] }.toList() }
        var hits = 0
        var total = 0
        try {
            val loaded = ComicTextReader.models(folder, 3)
            for ((page, lines) in expected.toSortedMap()) {
                val (argb, width, height) = pixels(File(root, "samples/$page"))
                val started = System.nanoTime()
                val pieces = ComicTextReader.read(argb, width, height, loaded)
                val ordered = ComicTextDecoding.ordered(pieces)
                println("$page (${(System.nanoTime() - started) / 1_000_000} ms): ${ordered.map { "${it.text} ${it.box} vertical=${it.vertical} lines=${it.lines}" }}")
                total += lines.size
                hits += lines.count { line -> pieces.any { it.text == line || it.text == line.replace("．．．", "…") } }
            }
        } finally {
            ComicTextReader.forget()
            folder.deleteRecursively()
        }
        println("$hits/$total expected lines read exactly")
        assertTrue("$hits/$total", total > 0 && hits * 10 >= total * 9)
    }
}
