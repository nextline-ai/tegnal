package work.nextline.tegnal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.roundToInt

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
            row(100f, 100f, 50f, 50f, 0.9f, 0.2f, 0.2f),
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

    /** The same threshold as iOS: a jagged balloon scoring about 0.27 is kept, noise under 0.25 is not. */
    @Test fun blocksScoringAQuarterAreKept() {
        assertEquals(0.25f, ComicTextDecoding.THRESHOLD, 0f)
        val found = detections(1024.0, 1024.0,
            row(200f, 200f, 100f, 100f, 0.9f, 0.3f, 0.2f),
            row(600f, 600f, 100f, 100f, 0.5f, 0.5f, 0.1f),
            row(800f, 200f, 100f, 100f, 0.9f, 0.2f, 0.1f),
        )
        assertEquals(listOf(0.27f, 0.25f), found.map { (it.score * 100).roundToInt() / 100f })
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
     * (image mode) choose by script; only works already in the target language keep ML Kit's page-wide reading. Long
     * strips are read like any page, in tiles (`testRecognizerFollowsTheWorkLanguage` on iOS).
     */
    @Test fun recognizerFollowsTheWorkLanguage() {
        assertEquals(ComicTextReader.Recognizer.Japanese, ComicTextReader.recognizer("ja", "ko"))
        assertEquals(null, ComicTextReader.recognizer("ja", "ja"))
        assertEquals(ComicTextReader.Recognizer.Known("en"), ComicTextReader.recognizer("en", "ko"))
        assertEquals(ComicTextReader.Recognizer.Known("zh"), ComicTextReader.recognizer("zh", "ko"))
        assertEquals(ComicTextReader.Recognizer.Known("ko"), ComicTextReader.recognizer("ko", "en"))
        assertEquals(null, ComicTextReader.recognizer("ko", "ko"))
        assertEquals(ComicTextReader.Recognizer.Script, ComicTextReader.recognizer(null, "ko"))
        assertEquals(ComicTextReader.Recognizer.Script, ComicTextReader.recognizer(null, "ja"))
    }

    /**
     * Pages up to twice as long as wide are detected whole; a strip or a wide page is cut into tiles across its whole
     * short side, 1.5 times as long, spread evenly, each overlapping the next by at least half the short side, at most
     * eight (four when reading light), longer tiles past that (`testLongPagesAreCutIntoOverlappingTiles` on iOS).
     */
    @Test fun longPagesAreCutIntoOverlappingTiles() {
        assertEquals(listOf(PageText.Box(0, 0, 1100, 1560)), ComicTextDecoding.tiles(1100, 1560))
        assertEquals(1, ComicTextDecoding.tiles(1000, 2000).size)
        assertEquals(2, ComicTextDecoding.tiles(1000, 2001).size)
        val tall = ComicTextDecoding.tiles(1100, 4696)
        assertEquals(listOf(0, 1015, 2031, 3046), tall.map { it.top })
        assertTrue(tall.all { it.left == 0 && it.right == 1100 && it.height == 1650 })
        val wide = ComicTextDecoding.tiles(3688, 1560)
        assertEquals(listOf(PageText.Box(0, 0, 2340, 1560), PageText.Box(1348, 0, 3688, 1560)), wide)
        for ((width, height, limit) in listOf(Triple(800, 24000, 8), Triple(800, 24000, ComicTextDecoding.LIGHT_TILES), Triple(1100, 4696, 8), Triple(30000, 900, 8))) {
            val tiles = ComicTextDecoding.tiles(width, height, limit)
            val down = height > width
            val short = minOf(width, height)
            assertTrue(tiles.size <= limit)
            assertEquals(0, if (down) tiles.first().top else tiles.first().left)
            assertEquals(maxOf(width, height), if (down) tiles.last().bottom else tiles.last().right)
            for ((a, b) in tiles.zipWithNext()) {
                val overlap = if (down) a.bottom - b.top else a.right - b.left
                assertTrue("$width × $height: overlap $overlap", overlap >= short / 2 - 1)
            }
        }
        assertEquals(8, ComicTextDecoding.tiles(800, 24000).size)
        assertEquals(4, ComicTextDecoding.tiles(800, 24000, ComicTextDecoding.LIGHT_TILES).size)
    }

    /**
     * Blocks found in each tile come back in the page's coordinates, each balloon once: one cut by a tile edge is taken
     * whole from the neighbour that holds it, one found whole in two tiles is kept from the tile that owns its centre,
     * and one longer than the overlap, cut in every tile, is joined (`testTileBlocksReturnToThePageOnce` on iOS).
     */
    @Test fun tileBlocksReturnToThePageOnce() {
        val width = 1000
        val height = 3000
        val tiles = ComicTextDecoding.tiles(width, height)
        assertEquals(listOf(0 to 1500, 750 to 2250, 1500 to 3000), tiles.map { it.top to it.bottom })
        /** A balloon at page pixels [left, top, right, bottom] as tile [index] sees it (clipped to the tile). */
        fun seen(index: Int, score: Float, left: Int, top: Int, right: Int, bottom: Int): ComicTextDecoding.Block {
            val tile = tiles[index]
            return ComicTextDecoding.Block(
                score, left.toDouble() / width, (maxOf(top, tile.top) - tile.top).toDouble() / tile.height,
                right.toDouble() / width, (minOf(bottom, tile.bottom) - tile.top).toDouble() / tile.height,
            )
        }
        val found = listOf(
            listOf(
                seen(0, 0.8f, 100, 800, 300, 1000), // in the overlap of tiles 0 and 1, owned by 0
                seen(0, 0.9f, 300, 1400, 700, 1600), // cut by tile 0's bottom edge
                seen(0, 0.7f, 750, 1400, 950, 2300), // a long balloon, cut
            ),
            listOf(
                seen(1, 0.95f, 102, 804, 298, 1004), // the same balloon, stronger, but not owned by tile 1
                seen(1, 0.85f, 300, 1400, 700, 1600), // whole here
                seen(1, 0.6f, 750, 1400, 950, 2300), // cut again
            ),
            listOf(
                seen(2, 0.75f, 750, 1400, 950, 2300), // and again
                seen(2, 0.9f, 400, 2600, 600, 2800),
            ),
        )
        val blocks = ComicTextDecoding.merged(found, tiles, width, height)
        fun pixels(block: ComicTextDecoding.Block) = listOf(block.left * width, block.top * height, block.right * width, block.bottom * height).map { it.roundToInt() }
        val boxes = blocks.map(::pixels)
        assertEquals(boxes.toString(), 4, blocks.size)
        assertTrue(boxes.toString(), boxes.contains(listOf(100, 800, 300, 1000)))
        assertTrue("the cut balloon comes back whole once: $boxes", boxes.count { it[0] == 300 } == 1 && boxes.contains(listOf(300, 1400, 700, 1600)))
        assertTrue("the long balloon is joined: $boxes", boxes.contains(listOf(750, 1400, 950, 2300)))
        assertTrue(boxes.contains(listOf(400, 2600, 600, 2800)))
        assertEquals(blocks.map { it.score }.sortedDescending(), blocks.map { it.score })
        // One tile: the detector's blocks as they are.
        val one = listOf(listOf(ComicTextDecoding.Block(0.5f, 0.1, 0.1, 0.2, 0.2)))
        assertEquals(one[0], ComicTextDecoding.merged(one, listOf(PageText.Box(0, 0, 100, 100)), 100, 100))
    }

    /** Tile masks make one page mask: each lands where its tile lies, and the stronger value wins where tiles overlap. */
    @Test fun tileMasksMakeOnePageMask() {
        val side = 8
        // A 10 × 30 page measured as is; tiles at rows 0–15 and 10–30, each drawn 4 × 6 or 4 × 8 in the square.
        val mask = FloatArray(10 * 30)
        fun constant(value: Float) = FloatArray(side * side) { value }
        ComicTextTypesetting.stamp(constant(0.2f), side, 4.0, 6.0, ComicTextTypesetting.Area(0.0, 0.0, 1.0, 0.5), mask, 10, 30)
        ComicTextTypesetting.stamp(constant(0.9f), side, 4.0, 8.0, ComicTextTypesetting.Area(0.0, 10.0 / 30, 1.0, 20.0 / 30), mask, 10, 30)
        assertEquals(0.2f, mask[5 * 10 + 3], 1e-6f)
        assertEquals(0.9f, mask[12 * 10 + 3], 1e-6f) // the overlap keeps the stronger
        assertEquals(0.9f, mask[29 * 10 + 9], 1e-6f)
        // Lettering one tile cut at its edge comes whole from the other.
        val cut = FloatArray(10 * 30)
        val upper = FloatArray(side * side).also { values -> for (y in 4 until 6) for (x in 0 until 4) values[y * side + x] = 1f }
        val lower = FloatArray(side * side).also { values -> for (y in 0 until 4) for (x in 0 until 4) values[y * side + x] = 1f }
        ComicTextTypesetting.stamp(upper, side, 4.0, 6.0, ComicTextTypesetting.Area(0.0, 0.0, 1.0, 0.5), cut, 10, 30)
        ComicTextTypesetting.stamp(lower, side, 4.0, 8.0, ComicTextTypesetting.Area(0.0, 10.0 / 30, 1.0, 20.0 / 30), cut, 10, 30)
        for (y in 11..18) assertTrue("row $y", cut[y * 10 + 5] > 0.5f)
        // A whole page stamped onto an empty mask matches the page's own mask inside the drawn part.
        val values = FloatArray(side * side) { (it % 7) / 7f }
        val stamped = FloatArray(6 * 6)
        ComicTextTypesetting.stamp(values, side, 4.0, 4.0, ComicTextTypesetting.Area(0.0, 0.0, 1.0, 1.0), stamped, 6, 6)
        val whole = ComicTextTypesetting.mask(values, side, 4.0, 4.0, 6, 6)
        for (y in 0 until 5) for (x in 0 until 5) assertEquals("$x,$y", whole[y * 6 + x], stamped[y * 6 + x], 1e-6f)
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
