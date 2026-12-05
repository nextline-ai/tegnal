package work.nextline.tegnal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ComicTextDecodingTest {
    /** One detector row: centre, size (square pixels), objectness and the two class scores. */
    private fun row(cx: Float, cy: Float, w: Float, h: Float, objectness: Float, first: Float, second: Float) =
        floatArrayOf(cx, cy, w, h, objectness, first, second)

    private fun detections(drawnWidth: Double, drawnHeight: Double, vararg rows: FloatArray) =
        ComicTextDecoding.blocks(rows.flatMap { it.toList() }.toFloatArray(), drawnWidth, drawnHeight)

    @Test fun rowsScoreObjectnessTimesTheBetterClassAndNormalizeToTheDrawnPage() {
        // A 512 × 1024 page drawn in the square.
        val found = detections(512.0, 1024.0,
            row(256f, 300f, 100f, 200f, 0.9f, 0.1f, 0.95f),
            row(100f, 100f, 50f, 50f, 0.9f, 0.3f, 0.2f),
            row(100f, 800f, 80f, 40f, 0.7f, 0.8f, 0.1f),
        )
        assertEquals(2, found.size)
        assertEquals(0.855f, found[0].score, 1e-4f)
        assertEquals(206.0 / 512, found[0].left, 1e-9)
        assertEquals(200.0 / 1024, found[0].top, 1e-9)
        assertEquals(306.0 / 512, found[0].right, 1e-9)
        assertEquals(400.0 / 1024, found[0].bottom, 1e-9)
        assertEquals(780.0 / 1024, found[1].top, 1e-9)
    }

    @Test fun boxesAreClippedToTheDrawnPageAndSpecksDropped() {
        val found = detections(1024.0, 512.0, row(10f, 100f, 60f, 40f, 0.9f, 0.9f, 0f), row(500f, 100f, 1f, 40f, 0.9f, 0.9f, 0f))
        assertEquals(1, found.size)
        assertEquals(0.0, found[0].left, 1e-9)
        assertEquals(40.0 / 1024, found[0].right, 1e-9)
    }

    @Test fun overlappingBlocksKeepTheStrongerOne() {
        val found = detections(1024.0, 1024.0,
            row(500f, 500f, 100f, 200f, 0.7f, 0.9f, 0f),
            row(502f, 504f, 98f, 196f, 0.95f, 0f, 0.95f),
            row(800f, 500f, 100f, 200f, 0.6f, 0.9f, 0f),
        )
        assertEquals(listOf(0.9025f, 0.54f), found.map { it.score }.map { (it * 10000).toInt() / 10000f })
    }

    @Test fun thePageKeepsItsShapeInTheSquare() {
        assertEquals(512 to 1024, ComicTextDecoding.drawnSize(1100, 2200))
        assertEquals(1024 to 726, ComicTextDecoding.drawnSize(1560, 1106))
        // Drawn from the top-left on black: below the page stays 0.
        val input = ComicTextPixels.detectorInput(IntArray(4 * 2) { 0xFFFFFFFF.toInt() }, 4, 2, side = 8)
        assertEquals(1f, input[0], 0f)
        assertEquals(1f, input[3 * 8 + 7], 0f)
        assertEquals(0f, input[4 * 8], 0f)
    }

    @Test fun greedyStopsAtTheEndAndNeverRepeatsAThreeTokenRun() {
        // The model would write 10 11 12 10 11 12 … forever; the second "10 11 12" is blocked, so 13 comes in its place.
        val read = ComicTextDecoding.greedy { ids ->
            val written = ids.size - 1
            FloatArray(20).also { logits ->
                assertEquals(ComicTextDecoding.START.toLong(), ids[0])
                if (written >= 7) logits[ComicTextDecoding.END] = 9f
                logits[listOf(10, 11, 12)[written % 3]] = 5f
                logits[13] = 4f
                logits[ComicTextDecoding.END] = maxOf(logits[ComicTextDecoding.END], 1f)
            }
        }
        assertEquals(listOf(10, 11, 12, 10, 11, 13, 10), read)
    }

    @Test fun greedyStopsAtTheLongestSequence() {
        val read = ComicTextDecoding.greedy { ids -> FloatArray(400).also { it[100 + ids.size] = 1f } }
        assertEquals(ComicTextDecoding.MAXIMUM_LENGTH - 1, read.size)
    }

    @Test fun textDropsSpecialTokensAndSpacesAndWidensAscii() {
        val vocabulary = listOf("[PAD]", "[UNK]", "[CLS]", "[SEP]", "[MASK]", "あ", " ", "!", "?", "A", "1")
        assertEquals("あ！？Ａ１", ComicTextDecoding.text(listOf(1, 5, 6, 7, 8, 9, 10, 3, 99), vocabulary))
    }

    @Test fun runsOfDotsBecomeOneEllipsis() {
        val vocabulary = listOf("", "", "", "", "", "待", "・", ".", "．", "…", "て")
        assertEquals("待…て", ComicTextDecoding.text(listOf(5, 6, 6, 6, 10), vocabulary))
        assertEquals("待…", ComicTextDecoding.text(listOf(5, 7, 7, 7), vocabulary))
        assertEquals("待…", ComicTextDecoding.text(listOf(5, 9, 9), vocabulary))
        assertEquals("待…", ComicTextDecoding.text(listOf(5, 9), vocabulary))
        assertEquals("A lone dot stays, as a full-width dot", "待．", ComicTextDecoding.text(listOf(5, 7), vocabulary))
        assertEquals("待．て", ComicTextDecoding.text(listOf(5, 8, 10), vocabulary))
    }

    @Test fun tallBlocksAreColumnsAndTheirCountFollowsTheCharacterSize() {
        // Nine characters in three lines of three: 90 × 90 with 30-pixel characters.
        assertEquals(false to 3, ComicTextDecoding.layout(90.0, 90.0, 9))
        assertEquals(true to 2, ComicTextDecoding.layout(60.0, 150.0, 10))
        assertEquals(false to 1, ComicTextDecoding.layout(300.0, 30.0, 10))
        assertEquals(true to 1, ComicTextDecoding.layout(30.0, 300.0, 10))
        assertEquals("A box with no width reads as one column", true to 1, ComicTextDecoding.layout(0.0, 30.0, 3))
    }

    @Test fun withoutPanelsBlocksReadInRowsFromTheTopEachRightToLeft() {
        fun piece(name: String, left: Int, top: Int) = PageText.Piece(PageText.Box(left, top, left + 50, top + 100), name, "ja", 1)
        val ordered = ComicTextDecoding.ordered(listOf(piece("c", 100, 400), piece("b", 100, 20), piece("a", 600, 0), piece("d", 600, 380)))
        assertEquals(listOf("a", "b", "d", "c"), ordered.map { it.text })
    }

    @Test fun cropsGrowByTheMarginFloorTheirStartAndRoundTheirEnd() {
        // A 400 × 500 block on a 1000 × 1000 page: 20 and 25 pixels of margin, give or take rounding.
        val crop = ComicTextDecoding.pixels(ComicTextDecoding.Block(1f, 0.1003, 0.2003, 0.5003, 0.7003), 1000, 1000)
        assertEquals(listOf(80, 175, 520, 725), listOf(crop.left, crop.top, crop.right, crop.bottom))
        assertEquals(PageText.Box(0, 0, 100, 100), ComicTextDecoding.pixels(ComicTextDecoding.Block(1f, 0.0, 0.0, 1.0, 1.0), 100, 100))
    }

    @Test fun resizingMatchesPillowsBilinear() {
        // Same size: unchanged. Shrinking widens the triangle filter over the neighbours, as Pillow does.
        val pixels = intArrayOf(0, 100, 200, 255)
        assertEquals(pixels.toList(), ComicTextPixels.resize({ x, y -> pixels[y * 2 + x] }, 2, 2, 2, 2).toList())
        val ramp = IntArray(16) { (it % 4) * 80 }
        // Pillow: Image.fromarray(ramp, 'L').resize((2, 2), BILINEAR) → [[57, 183], [57, 183]].
        assertEquals(listOf(57, 183, 57, 183), ComicTextPixels.resize({ x, y -> ramp[y * 4 + x] }, 4, 4, 2, 2).toList())
    }

    /**
     * Japanese works keep Manga OCR; other known languages go block by block with ML Kit; pages of no known language
     * (image mode) choose by script; long strips of other languages and works in the target language keep ML Kit's
     * page-wide reading (`testRecognizerFollowsTheWorkLanguage` on iOS).
     */
    @Test fun recognizerFollowsTheWorkLanguage() {
        assertEquals(ComicTextReader.Recognizer.Japanese, ComicTextReader.recognizer("ja", "ko", 1100, 1560))
        assertEquals(null, ComicTextReader.recognizer("ja", "ja", 1100, 1560))
        assertEquals(ComicTextReader.Recognizer.Japanese, ComicTextReader.recognizer("ja", "ko", 800, 9000))
        assertEquals(ComicTextReader.Recognizer.Known("en"), ComicTextReader.recognizer("en", "ko", 1100, 1560))
        assertEquals(ComicTextReader.Recognizer.Known("zh"), ComicTextReader.recognizer("zh", "ko", 1100, 1560))
        assertEquals(null, ComicTextReader.recognizer("ko", "ko", 1100, 1560))
        assertEquals(null, ComicTextReader.recognizer("ko", "en", 800, 9000))
        assertEquals(ComicTextReader.Recognizer.Script, ComicTextReader.recognizer(null, "ko", 1100, 1560))
        assertEquals(ComicTextReader.Recognizer.Script, ComicTextReader.recognizer(null, "ja", 2000, 1400))
    }

    /** Kana go to Manga OCR when no language is known; a tall block ML Kit read nothing of tries it where it may be CJK. */
    @Test fun blocksChooseTheirReaderByScript() {
        val ocr = ComicTextDecoding.BlockReader.MANGA_OCR
        val kit = ComicTextDecoding.BlockReader.TEXT_RECOGNITION
        val none = ComicTextDecoding.BlockReader.NONE
        assertEquals(ocr, ComicTextDecoding.reader("どうしてここにいるの？", tall = true, language = null))
        assertEquals(ocr, ComicTextDecoding.reader("ドキドキ", tall = false, language = null))
        assertEquals(kit, ComicTextDecoding.reader("ARE YOU REALLY OKAY?", tall = false, language = null))
        assertEquals(kit, ComicTextDecoding.reader("내일 아침 역에서 만나자", tall = false, language = null))
        assertEquals(kit, ComicTextDecoding.reader("這樣太狡猾了", tall = true, language = null))
        assertEquals(ocr, ComicTextDecoding.reader("", tall = true, language = null))
        assertEquals(none, ComicTextDecoding.reader("…", tall = false, language = null))
        assertEquals(kit, ComicTextDecoding.reader("WAIT", tall = false, language = "en"))
        assertEquals(none, ComicTextDecoding.reader("", tall = true, language = "en"))
        assertEquals(ocr, ComicTextDecoding.reader("", tall = true, language = "zh"))
        assertTrue(ComicTextDecoding.hasCjk("你好"))
        assertFalse(ComicTextDecoding.hasCjk("ＡＢＣ"))
    }

    @Test fun blocksAreReadWithRoomAndJoinedBalloonsKeepTheirOwnBoxes() {
        val block = ComicTextDecoding.Block(0.9f, 0.5, 0.5, 0.6, 0.6)
        val area = ComicTextDecoding.readingArea(block, 1000, 1000)
        for ((value, wanted) in listOf(area.left to 488, area.top to 488, area.right to 612, area.bottom to 612)) assertEquals(wanted.toDouble(), value.toDouble(), 1.0)
        val crop = PageText.Box(200, 400, 800, 600)
        assertEquals(PageText.Box(200, 400, 440, 520), ComicTextDecoding.groupBox(PageText.Box(220, 420, 420, 500), crop))
        assertEquals(200, ComicTextDecoding.groupBox(PageText.Box(205, 420, 300, 500), crop).left)
        // Rows from the top: right to left for Japanese, left to right otherwise.
        fun piece(text: String, left: Int) = PageText.Piece(PageText.Box(left, 100, left + 50, 150), text, "en", 1)
        val row = listOf(piece("a", 10), piece("b", 300))
        assertEquals(listOf("b", "a"), ComicTextDecoding.ordered(row).map { it.text })
        assertEquals(listOf("a", "b"), ComicTextDecoding.ordered(row, rtl = false).map { it.text })
    }

    @Test fun greyIsPillowsLumaAndTransparencySitsOnWhite() {
        assertEquals(76, ComicTextPixels.gray(0xFFFF0000.toInt()))
        assertEquals(255, ComicTextPixels.gray(0x00000000))
        val input = ComicTextPixels.recognizerInput(IntArray(64) { 0xFF000000.toInt() }, 8, PageText.Box(0, 0, 8, 8))!!
        assertTrue(input.all { it == -1f })
        assertEquals(3 * 224 * 224, input.size)
        assertFalse(ComicTextPixels.recognizerInput(IntArray(64), 8, PageText.Box(0, 0, 3, 8)) != null)
    }
}
