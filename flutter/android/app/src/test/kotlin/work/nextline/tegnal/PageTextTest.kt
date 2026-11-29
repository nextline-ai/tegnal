package work.nextline.tegnal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import work.nextline.tegnal.PageText.Box
import work.nextline.tegnal.PageText.Piece

/**
 * Synthetic fixtures modelled on ML Kit's output (boxes in page pixels). ML Kit itself cannot run
 * on the JVM, so these check the geometry around it: tiling, merging and filtering.
 */
class PageTextTest {
    private fun column(left: Int, top: Int, height: Int, text: String, width: Int = 40) =
        Piece(Box(left, top, left + width, top + height), text, PageText.JAPANESE, 1)

    private fun row(left: Int, top: Int, width: Int, text: String, height: Int = 30, language: String = "en") =
        Piece(Box(left, top, left + width, top + height), text, language, 1, listOf(Box(left, top, left + width, top + height) to text))

    // A long webtoon strip, 720 × 14 400, lettered at 28 px.
    @Test fun tallStripKeepsLetterSize() {
        val plan = PageText.plan(720, 14_400)
        val glyph = 28.0 / plan.sample
        println("METRIC strip: sample=${plan.sample} tiles=${plan.tiles.size} glyph=${glyph}px")
        // ML Kit asks for at least 16 px per Latin character and 24 px for CJK.
        assertTrue("glyph $glyph px", glyph >= 24)
        // Tiles cover the whole strip, and each neighbour overlaps enough to hold a balloon.
        assertEquals(0, plan.tiles.first().top)
        assertEquals(14_400, plan.tiles.last().bottom)
        plan.tiles.zipWithNext().forEach { (a, b) -> assertTrue(a.bottom - b.top >= 256) }
        // Each tile is no taller than about twice its width, as a phone photo is.
        plan.tiles.forEach { assertTrue(it.height <= it.width * 2.5) }
    }

    @Test fun ordinaryPageIsReadWhole() {
        val plan = PageText.plan(1600, 2400)
        assertEquals(1, plan.sample)
        assertEquals(listOf(Box(0, 0, 1600, 2400)), plan.tiles)
        val large = PageText.plan(5000, 7000)
        assertEquals(1, large.tiles.size)
        assertTrue(7000 / large.sample <= 4096)
    }

    @Test fun veryLongStripStaysWithinTileBudget() {
        val plan = PageText.plan(800, 120_000)
        println("METRIC long strip: sample=${plan.sample} tiles=${plan.tiles.size}")
        assertTrue(plan.tiles.size <= PageText.TILE_LIMIT)
        assertEquals(120_000, plan.tiles.last().bottom)
    }

    // A vertical balloon of five columns read right to left, the last one a single kana; another
    // balloon stands 90 px to its left.
    @Test fun verticalBalloonStaysOneVerticalBalloon() {
        val pieces = listOf(
            column(800, 100, 240, "ちょっと"),
            column(750, 100, 220, "待って"),
            column(700, 100, 200, "くれよ"),
            column(650, 100, 180, "本当に"),
            column(600, 104, 44, "え"),
            column(470, 120, 200, "いやだ"),
            column(420, 120, 160, "ね"),
        )
        val balloons = PageText.layout(pieces)
        val first = balloons.first { it.text.startsWith("ちょっと") }
        println("METRIC vertical: balloons=${balloons.size} firstText=${first.text} vertical=${PageText.columns(first)}")
        assertEquals(2, balloons.size)
        assertEquals("ちょっと待ってくれよ本当にえ", first.text)
        assertTrue(PageText.columns(first))
    }

    // Line art read as a lone letter, and a hand-lettered balloon whose first line is "I".
    @Test fun loneLettersAreJunkButBalloonLinesStay() {
        val pieces = listOf(
            row(100, 100, 20, "I"),
            row(90, 136, 120, "KNOW!"),
            Piece(Box(900, 1200, 930, 1240), "Z", "en", 1, confidence = 0.31f),
            Piece(Box(400, 1600, 430, 1640), "l", "en", 1),
        )
        val balloons = PageText.layout(pieces)
        println("METRIC junk: kept=${balloons.map { it.text }}")
        assertEquals(listOf("I KNOW!"), balloons.map { it.text })
    }

    // Lines that sit in the overlap of two tiles are read twice; a line cut by a tile's edge is
    // read whole by its neighbour.
    @Test fun tileOverlapsAreReadOnce() {
        val tiles = listOf(Box(0, 0, 720, 1080), Box(0, 810, 720, 1890))
        val upper = listOf(
            row(100, 200, 300, "Hello there"),
            row(100, 850, 300, "Shared line"),
            row(100, 1060, 300, "Cut li", height = 20),
        )
        val lower = listOf(
            row(102, 851, 298, "Shared line"),
            row(100, 1060, 300, "Cut line here"),
            row(100, 1500, 300, "Lower line"),
        )
        val pieces = PageText.gather(tiles, listOf(upper, lower))
        println("METRIC tiles: ${pieces.map { it.text }}")
        assertEquals(listOf("Hello there", "Shared line", "Cut line here", "Lower line"), pieces.map { it.text }.sortedBy { t -> pieces.first { it.text == t }.box.top })
    }

    // What already worked stays: horizontal balloons side by side stay apart, lines of one merge.
    @Test fun horizontalBalloonsKeepTheirShape() {
        val pieces = listOf(
            row(100, 100, 200, "WHERE ARE"),
            row(110, 136, 180, "YOU GOING?"),
            row(500, 100, 200, "HOME, I"),
            row(510, 136, 160, "GUESS."),
        )
        val balloons = PageText.layout(pieces)
        assertEquals(listOf("WHERE ARE YOU GOING?", "HOME, I GUESS."), balloons.map { it.text })
        assertTrue(balloons.none(PageText::columns))
    }

    // A lone character in Korean or Japanese is a word, and two square kana lines read across.
    @Test fun loneCharactersOfCjkAndKoreanStay() {
        val pieces = listOf(
            row(100, 100, 30, "응", language = PageText.KOREAN),
            Piece(Box(600, 600, 640, 640), "え", PageText.JAPANESE, 1, listOf(Box(600, 600, 640, 640) to "え")),
            Piece(Box(600, 650, 640, 690), "嘘", PageText.JAPANESE, 1, listOf(Box(600, 650, 640, 690) to "嘘")),
        )
        val balloons = PageText.layout(pieces)
        assertEquals(listOf("응", "え嘘"), balloons.map { it.text })
        assertTrue(balloons.none(PageText::columns))
    }

    @Test fun wideStripIsCutAcross() {
        val plan = PageText.plan(14_400, 720)
        assertTrue(plan.tiles.size > 1)
        assertTrue(plan.tiles.all { it.top == 0 && it.bottom == 720 })
        assertEquals(14_400, plan.tiles.last().right)
    }

    @Test fun piecesMoveFromTileToPage() {
        val piece = Piece(Box(10, 20, 30, 40), "Hi", "en", 1, listOf(Box(10, 20, 30, 40) to "Hi"))
        val placed = piece.placed(0, 1000, 2.0)
        assertEquals(Box(20, 1040, 60, 1080), placed.box)
        assertEquals(Box(20, 1040, 60, 1080), placed.words[0].first)
    }

    @Test fun overlapRule() {
        assertTrue(PageText.overlaps(Box(0, 0, 100, 100), Box(50, 0, 150, 100)))
        assertTrue(!PageText.overlaps(Box(0, 0, 100, 100), Box(100, 0, 200, 100)))
    }
}
