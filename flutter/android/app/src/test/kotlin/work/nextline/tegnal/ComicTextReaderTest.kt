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
    private val root = generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "docs/ocr/model") }.firstOrNull { it.isDirectory }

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

    /** The coloured sample: three balloons (white, black with white lettering, grey with red) and two lines on the art. */
    @Test fun translationsAreSetWhereTheLetteringWas() {
        val folder = modelFolder()
        try {
            val (argb, width, height) = pixels(File(root, "samples/colors.png"))
            val read = ComicTextReader.readTypeset(argb, width, height, ComicTextReader.models(folder, 3))
            println(read.map { (piece, layout) -> "${piece.text} enclosed=${layout?.enclosed} label=${layout?.label} paper=${layout?.paper?.toString(16)} ink=${layout?.ink?.toString(16)}" })
            assertTrue("${read.size} blocks", read.size == 5)
            val layouts = read.map { it.second!! }
            assertTrue(layouts.all { it.patch != null && it.patchWidth > 0 && it.patch!!.size == it.patchWidth * it.patchHeight })
            val balloons = read.filter { it.second!!.enclosed }
            assertTrue("${balloons.size} balloons", balloons.size == 3)
            for ((piece, layout) in balloons) assertTrue(layout!!.label.width * width > piece.box.width * 1.5)
            assertTrue(balloons.any { luminance(it.second!!.paper) < 0.2 && it.second!!.ink?.let(::luminance)?.let { ink -> ink > 0.8 } == true })
            assertTrue(balloons.any { it.second!!.ink?.let { ink -> (ink shr 16) and 255 > 150 && (ink shr 8) and 255 < 100 } == true })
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
