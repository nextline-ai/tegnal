package work.nextline.tegnal

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapRegionDecoder
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.Looper
import com.google.android.gms.common.api.OptionalModuleApi
import com.google.android.gms.common.moduleinstall.ModuleInstall
import com.google.android.gms.common.moduleinstall.ModuleInstallRequest
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.common.MlKitException
import com.google.mlkit.common.model.DownloadConditions
import com.google.mlkit.genai.common.FeatureStatus
import com.google.mlkit.genai.prompt.Generation
import com.google.mlkit.nl.languageid.LanguageIdentification
import com.google.mlkit.nl.translate.TranslateLanguage
import com.google.mlkit.nl.translate.Translation
import com.google.mlkit.nl.translate.TranslatorOptions
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.Text
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizerOptionsInterface
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import com.google.mlkit.vision.text.japanese.JapaneseTextRecognizerOptions
import com.google.mlkit.vision.text.korean.KoreanTextRecognizerOptions
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull

/**
 * The native app's image translation on Android: ML Kit reads the text on the device, names its
 * language, and translates it on the device at once; on devices with Gemini Nano the AI model's
 * reading of the whole page then replaces it, as on iOS. Translation models download from Google
 * once per language pair; no image or text leaves the device.
 */
object ImageTranslator {
    private const val CHANNEL = "work.nextline.tegnal/translation"
    private val executor = Executors.newSingleThreadExecutor()
    /** The AI model works apart from reading pages, so a slow answer never holds up the next page. */
    private val modelExecutor = Executors.newSingleThreadExecutor()
    private val statusExecutor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var context: Context? = null

    fun register(context: Context, messenger: BinaryMessenger) {
        this.context = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                // Each language with its name in the app's language, as `Locale.localizedString` gives it.
                "languages" -> {
                    val display = java.util.Locale.forLanguageTag(call.argument<String>("display") ?: "en")
                    result.success(
                        TranslateLanguage.getAllLanguages().map { code ->
                            mapOf("code" to code, "name" to java.util.Locale.forLanguageTag(code).getDisplayName(display))
                        },
                    )
                }
                // Whether the on-device AI model can be used: "available", "downloadable",
                // "downloading" or "unavailable". `prepare` starts a download the device offers and
                // loads an installed model, so the first page does not wait for it.
                "aiStatus" -> {
                    val prepare = call.argument<Boolean>("prepare") == true
                    statusExecutor.execute {
                        val status = PageModel.status(prepare)
                        main.post { result.success(status) }
                    }
                }
                // The on-device AI model's translation of a page's lines, or null when it cannot give
                // one in time; the quick translation already shown then stays.
                "refine" -> {
                    val lines = call.argument<List<String>>("lines").orEmpty()
                    val target = call.argument<String>("target")
                    // Lines of the pages before, original and translated, so a page reads on from the last.
                    val context = call.argument<List<Map<String, String>>>("context").orEmpty()
                        .mapNotNull { pair -> pair["source"]?.let { source -> pair["translation"]?.let { source to it } } }
                    if (target == null) {
                        result.error("invalid", "A target language is required.", null)
                    } else {
                        modelExecutor.execute {
                            val outcome = runCatching { PageModel.translate(lines, target, context) }
                            main.post { result.success(outcome.getOrNull()) }
                        }
                    }
                }
                "translate" -> {
                    val path = call.argument<String>("path")
                    val target = call.argument<String>("target")
                    // The work's language tag when known, such as "japanese": only its recognizer reads the page.
                    val language = call.argument<String>("language")
                    if (path == null || target == null) {
                        result.error("invalid", "An image and a target language are required.", null)
                    } else {
                        executor.execute {
                            val outcome = runCatching { translate(File(path), target, language) }
                            main.post {
                                outcome.fold(
                                    onSuccess = { result.success(it) },
                                    onFailure = { error ->
                                        val code = (error as? TranslationFailure)?.code ?: "failed"
                                        result.error(code, error.message, null)
                                    },
                                )
                            }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private class TranslationFailure(val code: String, message: String) : Exception(message)

    /**
     * Gemini Nano through Android AICore translates a whole page at once, so speakers keep their
     * voice and a sentence split across balloons reads as one. It runs on the device, on the devices
     * that have it; one client serves every page, and its model is loaded before the first one.
     */
    private object PageModel {
        private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        private var client: com.google.mlkit.genai.prompt.GenerativeModel? = null
        @Volatile private var downloading = false
        /** Longest a page waits for the model before keeping the quick translation, as on iOS. */
        private const val LIMIT = 25_000L

        @Synchronized private fun model() = client ?: Generation.getClient().also { client = it }

        fun status(prepare: Boolean): String {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return "unavailable"
            return try {
                runBlocking {
                    val model = model()
                    when (model.checkStatus()) {
                        FeatureStatus.AVAILABLE -> {
                            if (prepare) scope.launch { runCatching { model.warmup() } }
                            "available"
                        }
                        FeatureStatus.DOWNLOADABLE -> {
                            if (prepare && !downloading) {
                                downloading = true
                                scope.launch {
                                    try { model.download().collect { } } catch (_: Throwable) { } finally { downloading = false }
                                }
                            }
                            if (downloading) "downloading" else "downloadable"
                        }
                        FeatureStatus.DOWNLOADING -> "downloading"
                        else -> "unavailable"
                    }
                }
            } catch (error: Throwable) {
                "unavailable"
            }
        }

        fun translate(lines: List<String>, target: String, context: List<Pair<String, String>>): List<String>? {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || lines.isEmpty()) return null
            val language = java.util.Locale.forLanguageTag(target).getDisplayLanguage(java.util.Locale.ENGLISH)
            val prompt = buildString {
                append("You translate the speech balloons of one comic page into natural, conversational $language. ")
                append("Keep each speaker's tone, keep names consistent with the earlier lines, and keep sound effects short. ")
                append("Reply with exactly one line per numbered line, in the form \"number. translation\", and nothing else.\n\n")
                if (context.isNotEmpty()) {
                    append("Earlier lines, already translated:\n")
                    context.takeLast(12).forEach { (source, translation) -> append("$source → $translation\n") }
                    append("\n")
                }
                append("Lines on this page:\n")
                lines.forEachIndexed { index, line -> append("${index + 1}. ${line.replace('\n', ' ')}\n") }
            }
            return try {
                runBlocking {
                    withTimeoutOrNull(LIMIT) {
                        val model = model()
                        if (model.checkStatus() != FeatureStatus.AVAILABLE) null
                        else parse(model.generateContent(prompt).candidates.firstOrNull()?.text.orEmpty(), lines.size)
                    }
                }
            } catch (error: Throwable) {
                null
            }
        }

        /** One translation for every numbered line, or nothing when the reply misses some. */
        fun parse(reply: String, count: Int): List<String>? {
            val found = HashMap<Int, String>()
            for (raw in reply.lines()) {
                val line = raw.trim()
                val mark = line.indexOfFirst { it == '.' || it == ')' }
                if (mark <= 0) continue
                val number = line.substring(0, mark).toIntOrNull() ?: continue
                val text = line.substring(mark + 1).trim()
                if (number in 1..count && text.isNotEmpty()) found.putIfAbsent(number, text)
            }
            return if (found.size == count) (1..count).map { found.getValue(it) } else null
        }
    }

    /** ML Kit's language code for a work's language tag, such as "japanese", when it has one. */
    private fun workLanguage(tag: String?): String? {
        val name = tag?.trim()?.lowercase().orEmpty()
        if (name.isEmpty()) return null
        val locale = java.util.Locale.getAvailableLocales().firstOrNull { it.getDisplayLanguage(java.util.Locale.ENGLISH).lowercase() == name }
        return locale?.language?.let(TranslateLanguage::fromLanguageTag)
    }

    /** Reads a page and translates it with ML Kit at once: the quick translation shown first. */
    private fun translate(file: File, target: String, languageTag: String?): Map<String, Any?> {
        val targetLanguage = TranslateLanguage.fromLanguageTag(target)
            ?: throw TranslationFailure("unsupportedLanguage", "This translation language is not available.")
        val known = workLanguage(languageTag)
        // A work already in the target language stays as drawn, without reading it.
        if (known == targetLanguage) throw TranslationFailure("alreadyTarget", "This image is already in the translation language.")
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) throw TranslationFailure("unsupported", "The image could not be read.")
        val width = bounds.outWidth.toDouble()
        val height = bounds.outHeight.toDouble()
        val blocks = PageText.layout(readPage(file, bounds.outWidth, bounds.outHeight, known))
        if (blocks.isEmpty()) throw TranslationFailure("noText", "No text was found in this image.")
        // Text already in the target language stays as drawn; only the rest is covered.
        val foreign = blocks.filter { it.language != targetLanguage }
        if (foreign.isEmpty()) throw TranslationFailure("alreadyTarget", "This image is already in the translation language.")
        val translated = HashMap<PageText.Piece, String>()
        for ((source, group) in foreign.groupBy { it.language }) {
            val translator = Translation.getClient(TranslatorOptions.Builder().setSourceLanguage(source).setTargetLanguage(targetLanguage).build())
            try {
                try {
                    Tasks.await(translator.downloadModelIfNeeded(DownloadConditions.Builder().build()))
                } catch (error: Exception) {
                    throw TranslationFailure("download", error.message ?: "The translation model could not be downloaded.")
                }
                for (block in group) translated[block] = Tasks.await(translator.translate(block.text))
            } finally {
                translator.close()
            }
        }
        return mapOf(
            "regions" to foreign.map { block ->
                mapOf(
                    "text" to translated[block],
                    "source" to block.text,
                    "left" to block.box.left / width,
                    "top" to block.box.top / height,
                    "width" to block.box.width / width,
                    "height" to block.box.height / height,
                    "vertical" to PageText.columns(block),
                    "lines" to block.lines,
                )
            },
        )
    }

    /**
     * Reads the page as [PageText.plan] says: an ordinary page whole, a long strip in overlapping
     * tiles at full width, each decoded alone so a long strip never sits in memory at once. The
     * pieces come back in the page's own pixels.
     */
    private fun readPage(file: File, width: Int, height: Int, known: String?): List<PageText.Piece> {
        val plan = PageText.plan(width, height)
        val region = if (plan.tiles.size > 1) {
            runCatching {
                @Suppress("DEPRECATION")
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) BitmapRegionDecoder.newInstance(file.path) else BitmapRegionDecoder.newInstance(file.path, false)
            }.getOrNull()
        } else {
            null
        }
        // A format the region decoder cannot cut is decoded whole once and cut from memory.
        val whole = if (plan.tiles.size == 1 || region == null) {
            BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = plan.sample })
                ?: throw TranslationFailure("unsupported", "The image could not be read.")
        } else {
            null
        }
        try {
            val read = plan.tiles.map { tile ->
                val bitmap = when {
                    whole != null && plan.tiles.size == 1 -> whole
                    whole != null -> {
                        val scale = whole.width.toDouble() / width
                        val left = (tile.left * scale).toInt().coerceIn(0, whole.width - 1)
                        val top = (tile.top * scale).toInt().coerceIn(0, whole.height - 1)
                        Bitmap.createBitmap(
                            whole, left, top,
                            (Math.ceil(tile.width * scale).toInt()).coerceIn(1, whole.width - left),
                            (Math.ceil(tile.height * scale).toInt()).coerceIn(1, whole.height - top),
                        )
                    }
                    else -> region!!.decodeRegion(Rect(tile.left, tile.top, tile.right, tile.bottom), BitmapFactory.Options().apply { inSampleSize = plan.sample })
                        ?: throw TranslationFailure("unsupported", "The image could not be read.")
                }
                try {
                    // Page pixels per decoded pixel, from the bitmap itself, as sampling rounds.
                    val scale = tile.width.toDouble() / bitmap.width
                    recognize(InputImage.fromBitmap(bitmap, 0), known).map { it.placed(tile.left, tile.top, scale) }
                } finally {
                    if (bitmap !== whole) bitmap.recycle()
                }
            }
            return PageText.gather(plan.tiles, read)
        } finally {
            whole?.recycle()
            region?.recycle()
        }
    }

    /**
     * Japanese and Korean need their own recognizers, and a translated page often mixes both, so
     * both read the page: Korean blocks come from the Korean reading, the rest from the Japanese
     * one where no Korean block covers it. Han text with no kana anywhere is read again as Chinese.
     */
    private fun recognize(image: InputImage, known: String? = null): List<PageText.Piece> {
        // A work whose language is known is read once, by the recognizer for its script.
        if (known != null) {
            val options: TextRecognizerOptionsInterface = when (known) {
                TranslateLanguage.JAPANESE -> JapaneseTextRecognizerOptions.Builder().build()
                TranslateLanguage.KOREAN -> KoreanTextRecognizerOptions.Builder().build()
                TranslateLanguage.CHINESE -> ChineseTextRecognizerOptions.Builder().build()
                else -> TextRecognizerOptions.DEFAULT_OPTIONS
            }
            return read(image, options).textBlocks.filter { it.boundingBox != null && it.text.isNotBlank() }.flatMap { block ->
                val language = if (PageText.cjk(known) || known == TranslateLanguage.KOREAN) language(block.text, known == TranslateLanguage.CHINESE) else known
                block.lines.flatMap { line -> segments(line, language) }
            }
        }
        val japanese = read(image, JapaneseTextRecognizerOptions.Builder().build())
        val korean = read(image, KoreanTextRecognizerOptions.Builder().build())
        val koreanBlocks = korean.textBlocks.filter { block -> block.boundingBox != null && block.text.any(::isHangul) }
        val chinese = japanese.text.none(::isKana) && japanese.text.any(::isHan) && koreanBlocks.isEmpty()
        val others = (if (chinese) read(image, ChineseTextRecognizerOptions.Builder().build()) else japanese).textBlocks
            .filter { block -> block.boundingBox != null && block.text.isNotBlank() && koreanBlocks.none { PageText.overlaps(box(it.boundingBox!!), box(block.boundingBox!!)) } }
        return (koreanBlocks + others).flatMap { block ->
            val language = language(block.text, chinese)
            block.lines.flatMap { line -> segments(line, language) }
        }
    }

    private fun box(rect: Rect) = PageText.Box(rect.left, rect.top, rect.right, rect.bottom)

    /** One recognized line in [PageText]'s terms, cut where it runs across two balloons. */
    private fun segments(line: Text.Line, language: String): List<PageText.Piece> {
        val bounds = line.boundingBox ?: return emptyList()
        val elements = line.elements.mapNotNull { element -> element.boundingBox?.let { box(it) to element.text } }
        // ML Kit gives no confidence for some scripts; zero then means "not given".
        val confidence = line.confidence.takeIf { it > 0f } ?: -1f
        return PageText.segments(box(bounds), line.text, elements, language, confidence)
    }

    private fun isKana(c: Char) = c in '\u3040'..'\u30FF'
    private fun isHan(c: Char) = c in '\u4E00'..'\u9FFF'
    private fun isHangul(c: Char) = c in '\uAC00'..'\uD7A3'

    private fun read(image: InputImage, options: TextRecognizerOptionsInterface): Text {
        val recognizer = TextRecognition.getClient(options)
        try {
            return whenInstalled(recognizer) { Tasks.await(recognizer.process(image)) }
        } catch (error: TranslationFailure) {
            throw error
        } catch (error: Exception) {
            throw TranslationFailure("recognition", error.message ?: "Text recognition is not available on this device.")
        } finally {
            recognizer.close()
        }
    }

    /**
     * Recognition models arrive through Google Play services. The manifest asks for them at install,
     * and a model still missing is requested here and waited for, up to a minute and a half.
     */
    private fun <T> whenInstalled(api: OptionalModuleApi, work: () -> T): T {
        val deadline = System.currentTimeMillis() + 90_000
        var requested = false
        while (true) {
            try {
                return work()
            } catch (error: Exception) {
                val missing = (error.cause as? MlKitException ?: error as? MlKitException)?.errorCode == MlKitException.UNAVAILABLE
                if (!missing || System.currentTimeMillis() > deadline) throw error
                if (!requested) {
                    requested = true
                    context?.let { ModuleInstall.getClient(it).installModules(ModuleInstallRequest.newBuilder().addApi(api).build()) }
                }
                Thread.sleep(1500)
            }
        }
    }

    /** A block's language: its script decides for Korean, Japanese and Chinese; other text is identified. */
    private fun language(text: String, chinese: Boolean): String {
        when {
            text.any(::isHangul) -> return TranslateLanguage.KOREAN
            text.any(::isKana) -> return TranslateLanguage.JAPANESE
            text.any(::isHan) -> return if (chinese) TranslateLanguage.CHINESE else TranslateLanguage.JAPANESE
        }
        val identifier = LanguageIdentification.getClient()
        val identified = try {
            whenInstalled(identifier) { Tasks.await(identifier.identifyLanguage(text)) }
        } catch (_: Exception) {
            "und"
        } finally {
            identifier.close()
        }
        return TranslateLanguage.fromLanguageTag(identified) ?: TranslateLanguage.ENGLISH
    }
}
