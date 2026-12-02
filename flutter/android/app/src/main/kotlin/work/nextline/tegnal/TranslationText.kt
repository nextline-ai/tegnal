package work.nextline.tegnal

/**
 * Tidies a balloon's recognized text before ML Kit translates it, and its reply after. ML Kit's
 * translation is a small model that goes through English for most pairs, so stray OCR spacing,
 * misread long-vowel marks or a heart at the end of a line easily turn a sentence into nonsense.
 *
 * Nothing is dropped from what the reader sees (user's rule, 2026-12-02: brackets and symbols are
 * never a reason to leave a balloon untranslated): brackets, quotes and decorative symbols at the
 * ends of a line are taken off, the words between them are translated, and they are put back.
 * Pure Kotlin, so JVM tests check it.
 */
object TranslationText {
    /** A line split for translation: [core] goes to the translator, [lead] and [tail] stay as drawn. */
    data class Prepared(val lead: String, val core: String, val tail: String)

    /** Brackets, quotes and decorations that wrap a line rather than say anything. */
    private const val WRAPPERS = "「」『』（）()【】[]［］〈〉《》〔〕<>＜＞\"“”'‘’″♡♥❤♪♫☆★✿※*＊~～〜 　\t\n"

    private const val KANA = "\\p{IsHiragana}ァ-ヺー"
    private const val CJK = "\\p{IsHan}${KANA}々〆"
    private val cjkSpace = Regex("(?<=[$CJK、。！？!?…])\\s+(?=[$CJK「『（(])|(?<=[$CJK])\\s+(?=[、。！？!?…])")
    private val katakanaBar = Regex("(?<=[ァ-ヺ])[一|｜丨](?=[ァ-ヺー!?！？…。、]|$)")
    private val kanaBar = Regex("(?<=[\\p{IsHiragana}])[|｜丨](?=[$KANA!?！？…。、]|$)")
    private val tilde = Regex("(?<=[$KANA])[~～〜]+")
    private val trailingSokuon = Regex("(?<=[\\p{IsHiragana}ァ-ヺ])[っッ]+(?=[!?！？…。、]|$)")
    private val ellipsis = Regex("(?:[…⋯]|\\.{2,}|・{2,}|。{2,})+")
    private val exclamations = Regex("[!！]{2,}")
    private val questions = Regex("[?？]{2,}")
    private val spaces = Regex("\\s{2,}")

    fun prepare(text: String, language: String): Prepared {
        val leadEnd = text.indexOfFirst { it !in WRAPPERS }
        if (leadEnd < 0) return Prepared(text, "", "")
        val tailStart = text.indexOfLast { it !in WRAPPERS } + 1
        var core = java.text.Normalizer.normalize(text.substring(leadEnd, tailStart), java.text.Normalizer.Form.NFKC)
        if (language == PageText.JAPANESE || language == PageText.CHINESE) core = core.replace(cjkSpace, "")
        if (language == PageText.JAPANESE) {
            core = core.replace(katakanaBar, "ー").replace(kanaBar, "ー").replace(tilde, "").replace(trailingSokuon, "")
        }
        core = core.replace(ellipsis, "…").replace(exclamations, "!").replace(questions, "?").replace(spaces, " ").trim()
        return Prepared(text.substring(0, leadEnd), core, text.substring(tailStart))
    }

    /** The translation with the line's own brackets and symbols back around it. */
    fun finish(prepared: Prepared, translation: String): String {
        // Comic lines seldom end in a full stop; the translator adds one the original did not have.
        fun withoutAddedStop(text: String) =
            if (text.endsWith('.') && !text.endsWith("..") && prepared.core.lastOrNull() !in setOf('.', '。', '．')) text.dropLast(1).trimEnd() else text
        var text = withoutAddedStop(translation.trim())
        // The translator wraps the line in its own quotes or brackets too; the original's are kept.
        if (prepared.lead.isNotBlank()) text = text.trimStart { it in WRAPPERS }
        if (prepared.tail.isNotBlank()) text = text.trimEnd { it in WRAPPERS }
        text = withoutAddedStop(text)
        if (text.isEmpty()) text = prepared.core
        return prepared.lead + text + prepared.tail
    }
}
