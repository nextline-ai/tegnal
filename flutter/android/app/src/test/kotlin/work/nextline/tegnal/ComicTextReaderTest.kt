package work.nextline.tegnal

import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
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

    @Test fun samplePagesReadAsTheReferenceDoes() {
        val models = root?.let { File(it, "publish/comic-text/android") }
        assumeTrue("The comic text model files are not on this computer.", models != null && File(models, "detector.onnx").isFile)
        val folder = java.nio.file.Files.createTempDirectory("comic-text").toFile()
        for (name in listOf("detector.onnx", "ocr-encoder.onnx", "ocr-decoder.onnx")) File(models!!, name).copyTo(File(folder, name), overwrite = true)
        File(root, "publish/comic-text/vocab.txt").copyTo(File(folder, "vocab.txt"), overwrite = true)
        val expected = Regex("\"(page\\d\\.png)\"\\s*:\\s*\\[(.*?)\\n \\]", RegexOption.DOT_MATCHES_ALL)
            .findAll(File(root, "samples/expected.json").readText())
            .associate { match -> match.groupValues[1] to Regex("\"text\"\\s*:\\s*\"([^\"]*)\"").findAll(match.groupValues[2]).map { it.groupValues[1] }.toList() }
        var hits = 0
        var total = 0
        try {
            val loaded = ComicTextReader.models(folder, 2)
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
