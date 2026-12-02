package work.nextline.tegnal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.ln

class ComicTextDecodingTest {
    /** The logit whose sigmoid is [probability]. */
    private fun logit(probability: Double) = ln(probability / (1 - probability)).toFloat()

    private fun query(label: Int, probability: Double, cx: Float, cy: Float, w: Float, h: Float): Pair<FloatArray, FloatArray> {
        val logits = FloatArray(3) { -10f }.also { it[label] = logit(probability) }
        return logits to floatArrayOf(cx, cy, w, h)
    }

    private fun detections(vararg queries: Pair<FloatArray, FloatArray>) =
        ComicTextDecoding.blocks(queries.flatMap { it.first.toList() }.toFloatArray(), queries.flatMap { it.second.toList() }.toFloatArray())

    @Test fun letteringCountsFromPointThreeAndBalloonsFromPointFour() {
        val found = detections(
            query(1, 0.31, 0.5f, 0.5f, 0.1f, 0.2f),
            query(2, 0.29, 0.2f, 0.2f, 0.1f, 0.1f),
            query(0, 0.35, 0.8f, 0.8f, 0.1f, 0.1f),
            query(0, 0.45, 0.8f, 0.2f, 0.1f, 0.1f),
        )
        assertEquals(listOf(ComicTextDecoding.Kind.BUBBLE, ComicTextDecoding.Kind.BALLOON_TEXT), found.map { it.kind })
        val text = found.last()
        assertEquals(0.45, text.left, 1e-6)
        assertEquals(0.4, text.top, 1e-6)
        assertEquals(0.55, text.right, 1e-6)
        assertEquals(0.6, text.bottom, 1e-6)
    }

    @Test fun boxesAreClippedToTheImageAndSpecksDropped() {
        val found = detections(query(2, 0.9, 0.02f, 0.5f, 0.1f, 0.1f), query(1, 0.9, 0.5f, 0.5f, 0.001f, 0.1f))
        assertEquals(1, found.size)
        assertEquals(0.0, found[0].left, 1e-9)
        assertEquals(0.07, found[0].right, 1e-6)
    }

    @Test fun overlappingLetteringKeepsTheStrongerFindButABalloonStays() {
        val found = detections(
            query(1, 0.7, 0.5f, 0.5f, 0.2f, 0.4f),
            query(2, 0.9, 0.5f, 0.52f, 0.18f, 0.38f),
            query(0, 0.8, 0.5f, 0.5f, 0.3f, 0.5f),
        )
        assertEquals(listOf(ComicTextDecoding.Kind.FREE_TEXT, ComicTextDecoding.Kind.BUBBLE), found.map { it.kind })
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

    @Test fun cropsFloorTheirStartAndRoundTheirEnd() {
        val block = ComicTextDecoding.Block(ComicTextDecoding.Kind.FREE_TEXT, 1f, 0.105, 0.2, 0.5049, 0.9999)
        assertEquals(PageText.Box(10, 20, 50, 100), ComicTextDecoding.pixels(block, 100, 100))
    }

    @Test fun resizingMatchesPillowsBilinear() {
        // Same size: unchanged. Shrinking widens the triangle filter over the neighbours, as Pillow does.
        val pixels = intArrayOf(0, 100, 200, 255)
        assertEquals(pixels.toList(), ComicTextPixels.resize({ x, y -> pixels[y * 2 + x] }, 2, 2, 2, 2).toList())
        val ramp = IntArray(16) { (it % 4) * 80 }
        // Pillow: Image.fromarray(ramp, 'L').resize((2, 2), BILINEAR) → [[57, 183], [57, 183]].
        assertEquals(listOf(57, 183, 57, 183), ComicTextPixels.resize({ x, y -> ramp[y * 4 + x] }, 4, 4, 2, 2).toList())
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
