package work.nextline.tegnal

import org.junit.Assert.assertEquals
import org.junit.Test
import work.nextline.tegnal.TranslationText.Prepared

class TranslationTextTest {
    private fun core(text: String, language: String = PageText.JAPANESE) = TranslationText.prepare(text, language).core

    @Test fun bracketsAndSymbolsAtTheEndsStayAsDrawnAroundTheTranslation() {
        val thought = TranslationText.prepare("（なるほど）", PageText.JAPANESE)
        assertEquals(Prepared("（", "なるほど", "）"), thought)
        assertEquals("（그렇구나）", TranslationText.finish(thought, "(그렇구나)."))
        val heart = TranslationText.prepare("好きだよ♡", PageText.JAPANESE)
        assertEquals("好きだよ", heart.core)
        assertEquals("좋아해♡", TranslationText.finish(heart, "좋아해"))
        val quote = TranslationText.prepare("「やめて！」", PageText.JAPANESE)
        assertEquals("「그만해!」", TranslationText.finish(quote, "\"그만해!\""))
    }

    @Test fun aLineOfSymbolsAloneIsNotTranslated() {
        assertEquals("", core("♡♡"))
        assertEquals(Prepared("「」", "", ""), TranslationText.prepare("「」", PageText.JAPANESE))
    }

    @Test fun ocrSpacingAndMisreadMarksAreTidied() {
        assertEquals("それは本当?", core("そ れ は 本当 ？"))
        assertEquals("スーパー", core("ス一パ｜"))
        assertEquals("The kanji for one stays", "パン一つ", core("パン一つ"))
        assertEquals("あの", core("あの～"))
        assertEquals("待て!", core("待てっ！！"))
        assertEquals("そうか…", core("そうか・・・"))
        assertEquals("Latin text keeps its spaces", "I told you", core("I  told you", "en"))
    }

    @Test fun aFullStopTheOriginalDidNotHaveIsDropped() {
        assertEquals("정말", TranslationText.finish(Prepared("", "本当", ""), "정말."))
        assertEquals("그래.", TranslationText.finish(Prepared("", "そう。", ""), "그래."))
        assertEquals("글쎄...", TranslationText.finish(Prepared("", "さあ…", ""), "글쎄..."))
    }
}
