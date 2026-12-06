package work.nextline.tegnal

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapRegionDecoder
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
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
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.TextRecognizerOptionsInterface
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import com.google.mlkit.vision.text.japanese.JapaneseTextRecognizerOptions
import com.google.mlkit.vision.text.korean.KoreanTextRecognizerOptions
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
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
    /** The channel, kept to send a page's reading steps back to Dart as they happen (translation skeleton). */
    private var channel: MethodChannel? = null

    fun register(context: Context, messenger: BinaryMessenger) {
        this.context = context.applicationContext
        val channel = MethodChannel(messenger, CHANNEL).also { this.channel = it }
        channel.setMethodCallHandler { call, result ->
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
                    val terms = call.argument<List<Map<String, String>>>("terms").orEmpty()
                    if (target == null) {
                        result.error("invalid", "A target language is required.", null)
                    } else {
                        modelExecutor.execute {
                            val outcome = runCatching {
                                PageModel.improve(lines, target, terms)
                            }
                            main.post { result.success(outcome.getOrNull()) }
                        }
                    }
                }
                // The Settings Assistant's on-device answer (settings_on_device.dart): Gemini Nano's text for one
                // prompt, only when the model is installed. Never downloads; an error tells Dart to fall back.
                "assistGenerate" -> {
                    val prompt = call.argument<String>("prompt")
                    if (prompt.isNullOrBlank()) {
                        result.error("invalid", "A prompt is required.", null)
                    } else {
                        modelExecutor.execute {
                            val outcome = runCatching { PageModel.generate(prompt) }
                            main.post {
                                val text = outcome.getOrNull()
                                if (text != null) result.success(text)
                                else result.error("unavailable", outcome.exceptionOrNull()?.message ?: "Gemini Nano gave no answer.", null)
                            }
                        }
                    }
                }
                "translate" -> {
                    val path = call.argument<String>("path")
                    val target = call.argument<String>("target")
                    // The work's language tag when known, such as "japanese": only its recognizer reads the page.
                    val language = call.argument<String>("language")
                    val improved = call.argument<Boolean>("improved") == true
                    val rtl = call.argument<Boolean>("rtl") == true
                    // Sound effects stay as drawn: known effects and short lettering outside balloons.
                    val keepEffects = call.argument<Boolean>("keepEffects") != false
                    // The comic text models' folder when they are downloaded and turned on (`ComicTextModelStore`).
                    val comicText = call.argument<String>("comicText")?.let { File(it) to (call.argument<Int>("comicTextVersion") ?: 0) }
                    // AI translation translates the lines elsewhere (the chat server): ML Kit only reads them.
                    val machine = call.argument<Boolean>("machine") != false
                    // The id Dart hears this page's steps under (the detected blocks, then each block as it is read), so
                    // the reader shows the page's translation on its way; none when Dart does not listen.
                    val steps = call.argument<Int>("steps")
                    val step: ((Map<String, Any?>) -> Unit)? = steps?.let { id ->
                        { message -> main.post { this.channel?.invokeMethod("translationStep", message + ("id" to id)) } }
                    }
                    if (path == null || target == null) {
                        result.error("invalid", "An image and a target language are required.", null)
                    } else {
                        executor.execute {
                            val outcome = runCatching { translate(File(path), target, language, improved, rtl, keepEffects, comicText, machine, step) }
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
                // The comic text models were replaced or deleted: their sessions go, after any page being read.
                "comicTextForget" -> {
                    executor.execute {
                        ComicTextReader.forget()
                        main.post { result.success(null) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private class TranslationFailure(val code: String, message: String) : Exception(message)

    /** Balloons read again on their own, at most, on one page. */
    private const val MAXIMUM_BALLOON_READS = 10

    /**
     * Recognizers and translators load their models once and serve every page. Pages are read on
     * one thread, so they are only touched there.
     */
    private val recognizers = HashMap<String, TextRecognizer>()
    private val translators = HashMap<String, com.google.mlkit.nl.translate.Translator>()

    /** A hot or power-saving phone reads each page once, without closer second readings. */
    private fun isLight(): Boolean {
        val power = context?.getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return false
        if (power.isPowerSaveMode) return true
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && power.currentThermalStatus >= PowerManager.THERMAL_STATUS_SEVERE
    }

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

        /**
         * One prompt's answer for the Settings Assistant, or null when the model is not installed or does not answer in
         * time. Never starts a download: `checkStatus` only reads AICore's state.
         */
        fun generate(prompt: String): String? {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return null
            return runBlocking {
                withTimeoutOrNull(LIMIT) {
                    val model = model()
                    if (model.checkStatus() != FeatureStatus.AVAILABLE) return@withTimeoutOrNull null
                    model.generateContent(prompt).candidates.firstOrNull()?.text?.takeIf { it.isNotBlank() }
                }
            }
        }

        fun improve(
            lines: List<String>, target: String, terms: List<Map<String, String>>,
        ): Map<String, Any>? {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || lines.isEmpty()) return null
            val language = java.util.Locale.forLanguageTag(target).getDisplayLanguage(java.util.Locale.ENGLISH)
            val prompt = buildString {
                if (target.substringBefore('-') == "ko") {
                    append("원문의 뜻, 이름, 호칭, 존댓말과 반말을 유지하고 숙어와 감탄사는 앞뒤 상황에 맞춰 한국어로 옮기세요. 원문 글자를 남기지 마세요. ")
                } else {
                    append("Translate into natural $language. Preserve meaning, names, forms of address, and register. ")
                }
                append("The input comes from comic OCR. Translate understandable dialogue, thoughts, captions, and short spoken reactions. ")
                append("For sound effects, onomatopoeia and meaningless OCR noise write only SKIP. Translate uncertain dialogue. ")
                append("Keep the original's brackets and symbols, and translate the text inside them too. ")
                append("Return only a JSON object with balloons: [{id, text}], one result per numeric ID, ")
                append("and terms: [{source, translation}], up to five names or forms of address copied exactly from both versions.\n")
                if (terms.isNotEmpty()) append("Established terms: ${JSONArray(terms.take(24))}\n")
                val input = JSONArray()
                lines.forEachIndexed { index, line -> input.put(JSONObject().put("id", index + 1).put("source", line)) }
                append("OCR items in reading order: $input\n")
                append("Final check: use {\"id\": number, \"text\": \"SKIP\"} for sound effects or OCR noise. Do not transliterate them.")
            }
            return runBlocking {
                withTimeoutOrNull(LIMIT) {
                    val model = model()
                    if (model.checkStatus() != FeatureStatus.AVAILABLE) return@withTimeoutOrNull null
                    val response = model.generateContent(prompt).candidates.firstOrNull()?.text.orEmpty()
                    val start = response.indexOf('{')
                    val end = response.lastIndexOf('}')
                    if (start < 0 || end <= start) return@withTimeoutOrNull null
                    val page = JSONObject(response.substring(start, end + 1))
                    fun objects(key: String): List<JSONObject> {
                        val values = page.optJSONArray(key) ?: return emptyList()
                        return (0 until values.length()).mapNotNull(values::optJSONObject)
                    }
                    mapOf(
                        "balloons" to objects("balloons").filter { it.opt("text") is String }.map { mapOf("id" to it.optInt("id"), "text" to it.optString("text")) },
                        "terms" to objects("terms").take(5).map { mapOf("source" to it.optString("source"), "translation" to it.optString("translation")) },
                    )
                }
            }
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
    private fun translate(
        file: File, target: String, languageTag: String?, improved: Boolean, rtl: Boolean, keepEffects: Boolean = true,
        comicText: Pair<File, Int>? = null,
        machine: Boolean = true,
        step: ((Map<String, Any?>) -> Unit)? = null,
    ): Map<String, Any?> {
        val targetLanguage = TranslateLanguage.fromLanguageTag(target)
            ?: throw TranslationFailure("unsupportedLanguage", "This translation language is not available.")
        val known = workLanguage(languageTag)
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) throw TranslationFailure("unsupported", "The image could not be read.")
        val width = bounds.outWidth.toDouble()
        val height = bounds.outHeight.toDouble()
        val layout = if (improved) ImprovedPageLayout.load(file, bounds.outWidth, bounds.outHeight) else null
        if (layout?.isUniform() == true) throw TranslationFailure("noText", "No text was found in this image.")
        val light = isLight()
        // The comic text models, when downloaded: a Japanese work's pages are read with Manga OCR; other languages and
        // pages of no known language (image mode) block by block, ML Kit reading each block (ComicTextReader.Recognizer).
        val comicUsable = comicText != null && targetLanguage != TranslateLanguage.JAPANESE
        // Where the comic text models set each translation, from their text mask (ComicTextTypesetting).
        val typeset = java.util.IdentityHashMap<PageText.Piece, ComicTextTypesetting.Layout>()
        // The page decoded and detected once, for every reading of it; a long strip in tiles, fewer when reading light.
        val tileLimit = if (light) ComicTextDecoding.LIGHT_TILES else ComicTextDecoding.MAXIMUM_TILES
        var decoded: DecodedPage? = null
        var detection: ComicTextReader.Detection? = null
        // Each patch is encoded once: for the block's step and again for the page's regions.
        val patches = java.util.IdentityHashMap<ComicTextTypesetting.Layout, ByteArray?>()
        /** The page is detected once; its blocks go to Dart at once (top-left fractions of the page). */
        fun detected(page: DecodedPage, models: ComicTextReader.Models): ComicTextReader.Detection =
            detection ?: ComicTextReader.detect(page.pixels, page.width, page.height, models, tileLimit).also { found ->
                detection = found
                // `light`: a hot or power-saving phone, where the reader's skeleton does not loop.
                step?.invoke(mapOf("kind" to "blocks", "light" to light, "blocks" to found.blocks.map { listOf(it.left, it.top, it.width, it.height) }))
            }
        /** Each block's pieces as soon as it is read, in the shape of the page's regions (their own text, untranslated). */
        val readStep: ((List<Pair<PageText.Piece, ComicTextTypesetting.Layout?>>) -> Unit)? = step?.let { send ->
            { read ->
                send(mapOf("kind" to "read", "regions" to read.map { (piece, layout) ->
                    if (layout != null) typesetRegion(piece, piece.text, layout, width, height, keepEffects, patches)
                    else mapOf(
                        "text" to piece.text, "source" to piece.text,
                        "left" to piece.box.left / width, "top" to piece.box.top / height,
                        "width" to piece.box.width / width, "height" to piece.box.height / height,
                        "vertical" to PageText.columns(piece), "lines" to piece.lines,
                    )
                }))
            }
        }
        fun keep(read: List<Pair<PageText.Piece, ComicTextTypesetting.Layout?>>): List<PageText.Piece> {
            typeset.clear()
            for ((piece, layout) in read) if (layout != null) typeset[piece] = layout
            return read.map { it.first }
        }
        fun readComic(): Pair<List<PageText.Piece>, Map<PageText.Piece, ImprovedPageLayout.Interior>>? {
            // A model that cannot run leaves the page to ML Kit, as before the models were downloaded.
            val read = runCatching {
                val page = decoded ?: decodeComicPage(file, bounds.outWidth, bounds.outHeight).also { decoded = it }
                val models = ComicTextReader.models(comicText!!.first, comicText.second)
                val found = detected(page, models)
                ComicTextReader.readTypeset(page.pixels, page.width, page.height, models, page.scale, detection = found, read = readStep)
            }.getOrNull() ?: return null
            val pieces = keep(read)
            // The blocks are whole balloons already: they are only ordered, never joined.
            val ordered = layout?.orderBalloons(pieces, rtl = true, join = false) ?: ComicTextDecoding.ordered(pieces)
            return ordered to emptyMap()
        }
        /**
         * Other languages, and pages of no known language, with the models: null leaves the page to ML Kit (no models,
         * a work already in the target language, a model that failed, or no lettering found, where ML Kit may still
         * read something).
         */
        fun readBlocks(hint: String?): Pair<List<PageText.Piece>, Map<PageText.Piece, ImprovedPageLayout.Interior>>? {
            val models = comicText ?: return null
            val recognizer = ComicTextReader.recognizer(hint, targetLanguage) ?: return null
            if (recognizer == ComicTextReader.Recognizer.Japanese) return null
            val read = runCatching {
                val page = decoded ?: decodeComicPage(file, bounds.outWidth, bounds.outHeight).also { decoded = it }
                val loaded = ComicTextReader.models(models.first, models.second)
                val found = detected(page, loaded)
                if (found.blocks.isEmpty()) null
                else ComicTextReader.readTypeset(page.pixels, page.width, page.height, loaded, page.scale, recognizer, found, readStep) { area, language ->
                    readArea(page, area, language)
                }
            }.getOrNull() ?: return null
            val pieces = keep(read)
            val source = hint ?: pieces.groupingBy { it.language }.eachCount().maxByOrNull { it.value }?.key
            val rightToLeft = rtl || source == TranslateLanguage.JAPANESE || source == TranslateLanguage.CHINESE
            val ordered = layout?.orderBalloons(pieces, rightToLeft, join = false) ?: ComicTextDecoding.ordered(pieces, rightToLeft)
            return ordered to emptyMap()
        }
        // `thorough` adds closer readings of balloons and doubtful areas to the page-wide one.
        fun read(hint: String?, thorough: Boolean): Pair<List<PageText.Piece>, Map<PageText.Piece, ImprovedPageLayout.Interior>> {
            if (comicUsable && hint == TranslateLanguage.JAPANESE) readComic()?.let { return it }
            readBlocks(hint)?.let { return it }
            val lines = readPage(file, bounds.outWidth, bounds.outHeight, hint)
            val likelyJapanese = hint == "ja" || hint == null && lines.any { it.text.any(::isKana) }
            val focused = if (thorough && layout != null && likelyJapanese)
                readInteriors(file, layout.interiors().take(MAXIMUM_BALLOON_READS)) else emptyMap()
            val recovered = if (thorough && improved && (focused.size < 2 || height > width * 2.15))
                recover(file, bounds.outWidth, bounds.outHeight, hint, lines) else lines
            val remaining = recovered.filterNot { line ->
                focused.values.any { PageText.overlaps(line.box, it.erase) }
            }
            if (layout == null) return PageText.layout(recovered) to emptyMap()
            val wholePage = PageText.layout(lines, keepUncertain = true)
            val refined = focused.keys.toList() + PageText.layout(remaining, tight = true, keepUncertain = true)
            val blocks = PageText.reconcileBalloons(wholePage, refined, focused.keys)
            return layout.orderBalloons(blocks, rtl || likelyJapanese || hint == "zh") to focused
        }
        // A translated edition can still contain images in the original language.
        val hinted = if (known != null && known != targetLanguage) read(known, !light) else null
        // A page the work's own language finds nothing foreign on is mostly a picture or already in
        // the target language: one quick page-wide reading tells.
        val (blocks, focused) = hinted?.takeIf { result -> result.first.any { it.language != targetLanguage } }
            ?: read(null, hinted == null && !light)
        if (blocks.isEmpty()) throw TranslationFailure("noText", "No text was found in this image.")
        val foreign = blocks.filter { it.language != targetLanguage }
        if (foreign.isEmpty()) throw TranslationFailure("alreadyTarget", "This image is already in the translation language.")
        val translated = HashMap<PageText.Piece, String>()
        // Without machine translation each block keeps its own text for the caller to translate.
        if (!machine) for (block in foreign) translated[block] = block.text
        for ((source, group) in if (machine) foreign.groupBy { it.language } else emptyMap()) {
            val pair = "$source>$targetLanguage"
            val translator = translators[pair] ?: Translation.getClient(
                TranslatorOptions.Builder().setSourceLanguage(source).setTargetLanguage(targetLanguage).build(),
            )
            try {
                // A download that stalls fails after two minutes instead of holding every later page.
                Tasks.await(translator.downloadModelIfNeeded(DownloadConditions.Builder().build()), 120, TimeUnit.SECONDS)
            } catch (error: Exception) {
                translators.remove(pair)
                translator.close()
                throw TranslationFailure("download", error.message ?: "The translation model could not be downloaded.")
            }
            translators[pair] = translator
            for (block in group) {
                // Brackets and symbols at the line's ends stay as drawn; the words between them are translated.
                val prepared = TranslationText.prepare(block.text, source)
                translated[block] = if (prepared.core.isEmpty()) block.text
                else TranslationText.finish(prepared, Tasks.await(translator.translate(prepared.core), 30, TimeUnit.SECONDS))
            }
        }
        return mapOf(
            "regions" to foreign.map { block ->
                typeset[block]?.let { return@map typesetRegion(block, translated[block], it, width, height, keepEffects, patches) }
                val focus = focused[block]
                val placement = focus?.let { it.label to it.background } ?: layout?.place(block.box, blocks.filter { it !== block }.map { it.box })
                fun coordinates(box: PageText.Box) = listOf(box.left / width, box.top / height, box.width / width, box.height / height)
                val box = block.box
                mapOf(
                    "text" to translated[block],
                    "source" to block.text,
                    "left" to box.left / width,
                    "top" to box.top / height,
                    "width" to box.width / width,
                    "height" to box.height / height,
                    "vertical" to PageText.columns(block),
                    "lines" to block.lines,
                    "placement" to placement?.first?.let(::coordinates),
                    "erase" to focus?.erase?.let(::coordinates),
                    // One to three letters stay as drawn even in a balloon; known effects outside one.
                    "leaveEffectOriginal" to (keepEffects && (PageText.shortLettering(block) || layout != null && focus == null &&
                        PageText.familiarEffect(block) && !layout.hasEnclosedPaper(box))),
                    "background" to placement?.second,
                )
            },
        )
    }

    /** A page decoded for the comic text models: ARGB [pixels] at [width] × [height], [scale] page pixels per decoded one. */
    private class DecodedPage(val pixels: IntArray, val width: Int, val height: Int, val scale: Double)

    /**
     * The page for the comic text models. It is decoded at most 4096 pixels on a side and 8 million
     * pixels in all: the detector sees it at 1024 × 1024, and a balloon keeps enough pixels for the
     * recognizer's 224 × 224 and for ML Kit. A page the detector reads in tiles (a webtoon strip,
     * `ComicTextDecoding.tiles`) keeps its short side up to 4096 instead of its long side, and is scaled
     * to exactly 8 million pixels when larger, rather than halved, so its lettering keeps its size.
     */
    private fun decodeComicPage(file: File, width: Int, height: Int): DecodedPage {
        val tiled = ComicTextDecoding.tiles(width, height).size > 1
        val limit = 8_000_000.0
        var sample = 1
        if (!tiled) {
            while (maxOf(width, height) / sample > 4096 || width.toLong() * height / (sample.toLong() * sample) > 8_000_000) sample *= 2
        }
        val scale = if (tiled) minOf(1.0, 4096.0 / minOf(width, height), Math.sqrt(limit / (width.toDouble() * height))) else 1.0
        // Decoded at the smallest power-of-two reduction that keeps at least the size wanted (no more than four
        // times its pixels), then scaled down to it.
        if (tiled) while (scale * sample * 2 <= 1.0 && width.toLong() * height / (sample.toLong() * sample) > limit * 4) sample *= 2
        val sampled = BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }) ?: throw TranslationFailure("unsupported", "The image could not be read.")
        val targetWidth = maxOf(1, Math.round(width * scale).toInt())
        val targetHeight = maxOf(1, Math.round(height * scale).toInt())
        val bitmap = if (tiled && sampled.width.toLong() * sampled.height > targetWidth.toLong() * targetHeight) {
            Bitmap.createScaledBitmap(sampled, targetWidth, targetHeight, true).also { if (it !== sampled) sampled.recycle() }
        } else {
            sampled
        }
        val decodedWidth = bitmap.width
        val decodedHeight = bitmap.height
        val pixels = try {
            IntArray(decodedWidth * decodedHeight).also { bitmap.getPixels(it, 0, decodedWidth, 0, 0, decodedWidth, decodedHeight) }
        } finally {
            bitmap.recycle()
        }
        return DecodedPage(pixels, decodedWidth, decodedHeight, width.toDouble() / decodedWidth)
    }

    /**
     * ML Kit's reading of [area] of a decoded page, in the work's [language] or (null) by script, as
     * lines in the decoded page's pixels. Small blocks are read enlarged so their short side has at
     * least 96 pixels.
     */
    private fun readArea(page: DecodedPage, area: PageText.Box, language: String?): List<PageText.Piece> {
        if (area.width < 4 || area.height < 4) return emptyList()
        val crop = Bitmap.createBitmap(page.pixels, area.top * page.width + area.left, page.width, area.width, area.height, Bitmap.Config.ARGB_8888)
        val grow = maxOf(1.0, 96.0 / minOf(area.width, area.height))
        val bitmap = if (grow > 1) {
            Bitmap.createScaledBitmap(crop, Math.round(area.width * grow).toInt(), Math.round(area.height * grow).toInt(), true)
        } else {
            crop
        }
        try {
            return recognize(InputImage.fromBitmap(bitmap, 0), language).map { it.placed(area.left, area.top, area.width.toDouble() / bitmap.width) }
        } finally {
            if (bitmap !== crop) bitmap.recycle()
            crop.recycle()
        }
    }

    /**
     * A region set from the comic text models' mask: the lettering painted out by a patch, the
     * label in the balloon's inside (or around the lettering, outlined, on the art), the page's own
     * paper and ink, and the original character height as the largest size.
     */
    private fun typesetRegion(
        block: PageText.Piece, text: String?, layout: ComicTextTypesetting.Layout, width: Double, height: Double, keepEffects: Boolean,
        patches: MutableMap<ComicTextTypesetting.Layout, ByteArray?>? = null,
    ): Map<String, Any?> {
        fun area(value: ComicTextTypesetting.Area) = listOf(value.left, value.top, value.width, value.height)
        val patch = if (patches != null && patches.containsKey(layout)) patches[layout] else layout.patch?.let { pixels ->
            val bitmap = Bitmap.createBitmap(pixels, layout.patchWidth, layout.patchHeight, Bitmap.Config.ARGB_8888)
            try {
                java.io.ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
            } finally {
                bitmap.recycle()
            }
        }.also { patches?.put(layout, it) }
        val box = block.box
        return mapOf(
            "text" to text,
            "source" to block.text,
            "left" to box.left / width,
            "top" to box.top / height,
            "width" to box.width / width,
            "height" to box.height / height,
            "vertical" to PageText.columns(block),
            "lines" to block.lines,
            "placement" to area(layout.label),
            "erase" to area(layout.erase),
            // One to three letters stay as drawn; a known effect too when it is on the art, not in a balloon.
            "leaveEffectOriginal" to (keepEffects && (PageText.shortLettering(block) || !layout.enclosed && PageText.familiarEffect(block))),
            "background" to ((0xff shl 24) or layout.paper),
            "ink" to layout.ink?.let { (0xff shl 24) or it },
            "patch" to patch,
            "patchArea" to area(layout.erase),
            "outlined" to !layout.enclosed,
            "characterHeight" to layout.characterHeight,
        )
    }

    private fun readInteriors(file: File, interiors: List<ImprovedPageLayout.Interior>): Map<PageText.Piece, ImprovedPageLayout.Interior> {
        if (interiors.isEmpty()) return emptyMap()
        @Suppress("DEPRECATION")
        val decoder = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) BitmapRegionDecoder.newInstance(file.path)
            else BitmapRegionDecoder.newInstance(file.path, false)
        }.getOrNull() ?: return emptyMap()
        return try {
            interiors.mapNotNull { interior ->
                val area = interior.ink
                val crop = decoder.decodeRegion(Rect(area.left, area.top, area.right, area.bottom), BitmapFactory.Options())
                    ?: return@mapNotNull null
                val scale = minOf(2.0, 950.0 / maxOf(crop.width, crop.height))
                val bitmap = Bitmap.createBitmap((crop.width * scale).toInt() + 48, (crop.height * scale).toInt() + 48, Bitmap.Config.ARGB_8888)
                val result = try {
                    Canvas(bitmap).apply {
                        drawColor(Color.WHITE)
                        drawBitmap(crop, null, RectF(24f, 24f, bitmap.width - 24f, bitmap.height - 24f), Paint(Paint.FILTER_BITMAP_FLAG))
                    }
                    runCatching { recognize(InputImage.fromBitmap(bitmap, 0), "ja") }.getOrDefault(emptyList())
                } finally {
                    crop.recycle()
                    bitmap.recycle()
                }
                val columns = result.filter { PageText.columns(it) || it.box.height > it.box.width * 1.25 }
                val useColumns = columns.isNotEmpty() && (columns.size * 2 >= result.size || area.height >= area.width)
                val extras = result.filter { line ->
                    line !in columns && line.text.none(Char::isDigit) && line.text.count(Char::isLetter) <= 2 && columns.none {
                        minOf(it.box.right, line.box.right) - maxOf(it.box.left, line.box.left) > line.box.width * .2
                    }
                }
                val ordered = if (useColumns) (columns + extras).sortedByDescending { it.box.centerX } else result.sortedBy { it.box.centerY }
                val text = ordered.joinToString("") { it.text }.replace(Regex("[・•⋯….]{2,}"), "……")
                if (text.none(Char::isLetter)) null
                else PageText.Piece(area, text, "ja", ordered.size, vertical = useColumns) to interior
            }.toMap()
        } finally {
            decoder.recycle()
        }
    }

    /**
     * Reads the page as [PageText.plan] says: an ordinary page whole, a long strip in overlapping
     * tiles at full width, each decoded alone so a long strip never sits in memory at once. The
     * pieces come back in the page's own pixels.
     */
    private fun recover(file: File, width: Int, height: Int, known: String?, lines: List<PageText.Piece>): List<PageText.Piece> {
        val areas = ImprovedPageLayout.recoveryAreas(width, height, lines)
        if (areas.isEmpty()) return lines
        @Suppress("DEPRECATION")
        val decoder = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) BitmapRegionDecoder.newInstance(file.path)
            else BitmapRegionDecoder.newInstance(file.path, false)
        }.getOrNull() ?: return lines
        val merged = lines.toMutableList()
        try {
            for (area in areas) {
                var sample = 1
                while (maxOf(area.width, area.height) / sample > 4096) sample *= 2
                val bitmap = decoder.decodeRegion(Rect(area.left, area.top, area.right, area.bottom),
                    BitmapFactory.Options().apply { inSampleSize = sample }) ?: continue
                try {
                    val read = runCatching { recognize(InputImage.fromBitmap(bitmap, 0), known) }.getOrNull() ?: continue
                    for (piece in read) {
                        val line = piece.placed(area.left, area.top, area.width.toDouble() / bitmap.width)
                        val box = line.box
                        if ((area.left > 0 && box.left < area.left + 3) || (area.right < width && box.right > area.right - 3) ||
                            (area.top > 0 && box.top < area.top + 3) || (area.bottom < height && box.bottom > area.bottom - 3)) continue
                        val matches = merged.filter { PageText.overlaps(it.box, box) }
                        if (matches.isEmpty()) merged.add(line)
                        else if (matches.size == 1 && matches.all { line.text.length >= it.text.length && line.confidence >= it.confidence + 0.03f }) {
                            merged.removeAll(matches.toSet())
                            merged.add(line)
                        }
                    }
                } finally {
                    bitmap.recycle()
                }
            }
        } finally {
            decoder.recycle()
        }
        return merged
    }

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
        // Korean and Chinese help but are not needed: a device missing one still reads the page.
        val korean = runCatching { read(image, KoreanTextRecognizerOptions.Builder().build()) }.getOrNull()
        val koreanBlocks = korean?.textBlocks.orEmpty().filter { block -> block.boundingBox != null && block.text.any(::isHangul) }
        val chinese = japanese.text.none(::isKana) && japanese.text.any(::isHan) && koreanBlocks.isEmpty()
        val others = (if (chinese) runCatching { read(image, ChineseTextRecognizerOptions.Builder().build()) }.getOrDefault(japanese) else japanese).textBlocks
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
        val key = options.javaClass.name
        val recognizer = recognizers.getOrPut(key) { TextRecognition.getClient(options) }
        // Retried loads ask Play services again after a minute and a half.
        installWaits[key]?.let { if (System.currentTimeMillis() - it > 90_000) installWaits.remove(key) }
        try {
            return whenInstalled(recognizer, key) { Tasks.await(recognizer.process(image), 60, TimeUnit.SECONDS) }
        } catch (error: TranslationFailure) {
            throw error
        } catch (error: Exception) {
            // A recognizer that failed loads again next time.
            recognizers.remove(key)?.close()
            throw TranslationFailure("recognition", error.message ?: "Text recognition is not available on this device.")
        }
    }

    /** When each missing model was first waited for, so every tile and page shares one wait. */
    private val installWaits = HashMap<String, Long>()

    /**
     * Recognition models arrive through Google Play services. The manifest asks for them at install,
     * and a model still missing is requested here and waited for, up to 45 seconds in all: once that
     * wait has passed, later reads fail at once instead of waiting again on each tile and page.
     */
    private fun <T> whenInstalled(api: OptionalModuleApi, key: String, work: () -> T): T {
        var requested = false
        while (true) {
            try {
                return work().also { installWaits.remove(key) }
            } catch (error: Exception) {
                val missing = (error.cause as? MlKitException ?: error as? MlKitException)?.errorCode == MlKitException.UNAVAILABLE
                val since = installWaits.getOrPut(key) { System.currentTimeMillis() }
                if (!missing || System.currentTimeMillis() - since > 45_000) throw error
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
            whenInstalled(identifier, "langid") { Tasks.await(identifier.identifyLanguage(text), 15, TimeUnit.SECONDS) }
        } catch (_: Exception) {
            "und"
        } finally {
            identifier.close()
        }
        return TranslateLanguage.fromLanguageTag(identified) ?: TranslateLanguage.ENGLISH
    }
}
