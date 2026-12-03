package work.nextline.tegnal

import android.os.Handler
import android.os.Looper
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.common.model.DownloadConditions
import com.google.mlkit.common.model.RemoteModelManager
import com.google.mlkit.nl.languageid.LanguageIdentification
import com.google.mlkit.nl.translate.TranslateLanguage
import com.google.mlkit.nl.translate.TranslateRemoteModel
import com.google.mlkit.nl.translate.Translation
import com.google.mlkit.nl.translate.Translator
import com.google.mlkit.nl.translate.TranslatorOptions
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Titles in the comics and video lists, translated on the device with ML Kit Translate (iOS:
 * `FeedTitleTranslation.swift`). Light rather than exact: a batch of the titles on screen at a time,
 * on its own thread apart from page translation, and only with language models already downloaded;
 * a list never waits for a download. Settings downloads the common ones when the switch goes on.
 */
object TitleTranslator {
    private const val CHANNEL = "work.nextline.tegnal/titles"
    private val executor = Executors.newSingleThreadExecutor()
    private val downloads = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    /** Only touched on [executor]. */
    private val translators = HashMap<String, Translator>()
    private val downloaded = HashMap<String, Boolean>()
    private val identifier by lazy { LanguageIdentification.getClient() }

    /** The languages most titles are in, downloaded when the switch is turned on. */
    private val common = listOf(TranslateLanguage.JAPANESE, TranslateLanguage.ENGLISH, TranslateLanguage.CHINESE, TranslateLanguage.KOREAN)

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                // Each title's translation, or null where it stays as it is.
                "translate" -> {
                    val texts = call.argument<List<String>>("texts").orEmpty()
                    val target = call.argument<String>("target")?.let(TranslateLanguage::fromLanguageTag)
                    if (target == null) {
                        main.post { result.success(texts.map { null }) }
                    } else {
                        executor.execute {
                            val translated = runCatching { translate(texts, target) }.getOrElse { texts.map { null } }
                            main.post { result.success(translated) }
                        }
                    }
                }
                // Downloads the common languages' models for the target; answers once they are in.
                "prepare" -> {
                    val target = call.argument<String>("target")?.let(TranslateLanguage::fromLanguageTag)
                    if (target == null) {
                        result.success(false)
                    } else {
                        downloads.execute {
                            val manager = RemoteModelManager.getInstance()
                            var ok = true
                            for (language in (common + target).distinct()) {
                                ok = runCatching {
                                    Tasks.await(manager.download(TranslateRemoteModel.Builder(language).build(), DownloadConditions.Builder().build()), 180, TimeUnit.SECONDS)
                                }.isSuccess && ok
                            }
                            executor.execute { downloaded.clear() }
                            main.post { result.success(ok) }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun translate(texts: List<String>, target: String): List<String?> = texts.map { text ->
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return@map null
        val source = language(trimmed) ?: return@map null
        if (source == target || !ready(source, target)) return@map null
        val pair = "$source>$target"
        val translator = translators.getOrPut(pair) {
            Translation.getClient(TranslatorOptions.Builder().setSourceLanguage(source).setTargetLanguage(target).build())
        }
        runCatching { Tasks.await(translator.translate(trimmed), 5, TimeUnit.SECONDS) }.getOrNull()
            ?.trim()?.takeIf { it.isNotEmpty() && it != trimmed }
    }

    /** Both languages' models are on the device; asked once per pair until Settings downloads more. */
    private fun ready(source: String, target: String): Boolean {
        fun has(language: String) = downloaded.getOrPut(language) {
            runCatching {
                Tasks.await(RemoteModelManager.getInstance().isModelDownloaded(TranslateRemoteModel.Builder(language).build()), 5, TimeUnit.SECONDS)
            }.getOrDefault(false)
        }
        return has(source) && has(target)
    }

    /** Korean, Japanese and Chinese by their letters; other text by language identification, quickly. */
    private fun language(text: String): String? {
        when {
            text.any { it in '가'..'힣' } -> return TranslateLanguage.KOREAN
            text.any { it in '぀'..'ヿ' } -> return TranslateLanguage.JAPANESE
            text.any { it in '一'..'鿿' } -> return TranslateLanguage.CHINESE
        }
        if (text.none { it.isLetter() }) return null
        val tag = runCatching { Tasks.await(identifier.identifyLanguage(text), 2, TimeUnit.SECONDS) }.getOrNull()
        if (tag == null || tag == "und") return TranslateLanguage.ENGLISH
        return TranslateLanguage.fromLanguageTag(tag)
    }
}
