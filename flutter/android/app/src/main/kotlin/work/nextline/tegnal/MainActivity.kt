package work.nextline.tegnal

import android.app.Activity
import android.app.PictureInPictureParams
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.PowerManager
import android.util.Rational
import androidx.webkit.ProxyConfig
import androidx.webkit.ProxyController
import androidx.webkit.WebViewFeature
import android.app.KeyguardManager
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.media.AudioManager
import android.net.ConnectivityManager
import android.os.CancellationSignal
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.view.WindowManager
import android.webkit.CookieManager
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import com.google.android.play.core.review.ReviewManagerFactory

class MainActivity : FlutterActivity() {
    private val privacyCover by lazy(LazyThreadSafetyMode.NONE) { PrivacyCover(this) }
    private var uiDisplayed = false
    private var resumed = false

    // Flutter draws into its own SurfaceView, the default, and turning the phone is Android's own animation. A
    // TextureView (1.8.0 to 1.8.3, so that the turn rotated the new layout) is drawn again by the window, and on
    // a 120 Hz phone only about half of the frames of a scrolling list were shown on time. Don't bring it back.

    /// iOS's active state: in front and receiving input. The app switcher, a picker or another
    /// window on top takes it away while the activity may stay resumed behind a live preview.
    /// Systems differ in which signal they send, so losing either one covers the window.
    private var topResumed = true
    private var focused = false

    /// The launch cover (the home scene's blurred still) stays until the Dart side reports the
    /// still on screen (`launchReady`), or a safety timeout ends it, once per process.
    private var launchSplashPending = true
    private val handler = Handler(Looper.getMainLooper())
    private val launchTimeout = Runnable { launchReady() }
    private var pendingCreate: Pair<File, MethodChannel.Result>? = null
    private var pendingOpen: MethodChannel.Result? = null
    private var pendingFolder: MethodChannel.Result? = null
    private var pendingFolderTree: MethodChannel.Result? = null
    private val localFolders by lazy(LazyThreadSafetyMode.NONE) { LocalFolderFiles(applicationContext) }
    private var pendingUnlock: MethodChannel.Result? = null
    /// Video mode's player: leaving the app floats it in its own window while this is set.
    private var pictureInPictureArmed = false
    private var pictureInPictureAspect = Rational(16, 9)
    private var screenChannel: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Edge to edge on every Android version, as Android 15 and later draw an app targeting
        // SDK 35 or above: the Flutter UI already keeps clear of the system bars by their insets.
        // The bars' transparency comes from the themes (styles.xml), so nothing here calls the
        // Window.setStatusBarColor / setNavigationBarColor that Android 15 deprecates;
        // WindowCompat.enableEdgeToEdge did, and Play Console listed them.
        WindowCompat.setDecorFitsSystemWindows(window, false)
        super.onCreate(savedInstanceState)
        // Opened from a cheat-sheet alert: the Dart side takes it and opens the lab on the sheet.
        LabSheetAlerts.take(intent)
        preferHighestRefreshRate()
        privacyCover.protectTaskSnapshot()
        // Plain black covers the window from the start, as the system launch screen does; the home scene fades in from it.
        privacyCover.show(launch = true)
    }

    /// The video plays in its own small window, which the privacy cover leaves in view.
    private fun floating(): Boolean = Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && isInPictureInPictureMode

    private fun pictureInPictureSupported(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun enterPictureInPicture(): Boolean {
        if (!pictureInPictureSupported() || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        // The system keeps the ratio between 1:2.39 and 2.39:1.
        val ratio = pictureInPictureAspect.toFloat().coerceIn(0.42f, 2.39f)
        val aspect = if (ratio == pictureInPictureAspect.toFloat()) pictureInPictureAspect else Rational((ratio * 1000).toInt(), 1000)
        return try {
            enterPictureInPictureMode(PictureInPictureParams.Builder().setAspectRatio(aspect).build())
        } catch (_: Exception) {
            false
        }
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        screenChannel?.invokeMethod("pictureInPictureChanged", isInPictureInPictureMode)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        LabSheetAlerts.take(intent)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == LabSheetAlerts.PERMISSION_REQUEST) LabSheetAlerts.permissionResult(applicationContext)
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        // Some systems reset the window's preference when the app returns to the front.
        preferHighestRefreshRate()
        revealContent()
    }

    override fun onFlutterUiDisplayed() {
        super.onFlutterUiDisplayed()
        if (!uiDisplayed && launchSplashPending) handler.postDelayed(launchTimeout, LAUNCH_TIMEOUT_MILLIS)
        uiDisplayed = true
        revealContent()
    }

    /// `willResignActive` / `didBecomeActive`: the app switcher shows a live preview of an app
    /// that keeps running, so the cover follows the front position rather than onPause.
    override fun onTopResumedActivityChanged(isTopResumedActivity: Boolean) {
        super.onTopResumedActivityChanged(isTopResumedActivity)
        topResumed = isTopResumedActivity
        if (isTopResumedActivity) revealContent() else if (!floating()) privacyCover.show()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        focused = hasFocus
        if (hasFocus) revealContent() else if (uiDisplayed && !floating()) privacyCover.show()
    }

    /// Home and Recents call this before onPause: the earliest moment to cover the window.
    override fun onUserLeaveHint() {
        // A video floating in its own window stays in view; everything else is covered.
        if (pictureInPictureArmed && enterPictureInPicture()) {
            super.onUserLeaveHint()
            return
        }
        privacyCover.show()
        super.onUserLeaveHint()
    }

    override fun onPause() {
        resumed = false
        if (!floating()) privacyCover.show()
        super.onPause()
    }

    override fun onStop() {
        privacyCover.show()
        // A launcher icon chosen in the shop changes only once the app is left (`AppIconSwitcher`).
        AppIconSwitcher.applyPending(applicationContext)
        super.onStop()
    }

    /// While the launch cover is pending, focus and resume changes leave it alone; afterwards
    /// returning only fades.
    private fun revealContent() {
        if (!uiDisplayed || !resumed || !topResumed || !focused || launchSplashPending) return
        privacyCover.hide(PrivacyCover.RESUME_FADE)
    }

    /// The home scene's first picture is on screen (or the safety timeout ran out): the launch
    /// cover fades out once, as soon as the window is also in front and focused.
    private fun launchReady() {
        if (!launchSplashPending) return
        launchSplashPending = false
        handler.removeCallbacks(launchTimeout)
        if (!uiDisplayed || !resumed || !topResumed || !focused) return
        privacyCover.hide(PrivacyCover.LAUNCH_FADE)
    }

    /// Asks for the display's fastest mode at its current resolution, as iOS gives ProMotion
    /// to apps that animate. Some Android systems otherwise hold third-party apps at 60 Hz;
    /// the system still lowers the rate for battery saving or heat.
    private fun preferHighestRefreshRate() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        @Suppress("DEPRECATION")
        val display = (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) display else windowManager.defaultDisplay) ?: return
        val current = display.mode
        val fastest = display.supportedModes
            .filter { it.physicalWidth == current.physicalWidth && it.physicalHeight == current.physicalHeight }
            .maxByOrNull { it.refreshRate } ?: return
        val attributes = window.attributes
        if (attributes.preferredDisplayModeId == fastest.modeId) return
        attributes.preferredDisplayModeId = fastest.modeId
        window.attributes = attributes
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Requests to sites a network filters by name, through Android's own network stack with ECH.
        EncryptedHelloTransport.register(this, flutterEngine.dartExecutor.binaryMessenger)
        // Which Chromium the website requests run on, so they name the browser they really are.
        WebStackInfo.register(this, flutterEngine.dartExecutor.binaryMessenger)
        // On-device image translation for the reader and the image viewer.
        ImageTranslator.register(this, flutterEngine.dartExecutor.binaryMessenger)
        // Titles in the comics and video lists.
        TitleTranslator.register(flutterEngine.dartExecutor.binaryMessenger)
        CensorDetector.register(flutterEngine.dartExecutor.binaryMessenger)
        // Which way the phone is held, for video mode's full player.
        DeviceTurn.register(this, flutterEngine.dartExecutor.binaryMessenger)
        DeviceProof.register(this, flutterEngine.dartExecutor.binaryMessenger)
        // Learning mode's sounds, on the media volume.
        StudySound.register(this, flutterEngine.dartExecutor.binaryMessenger)
        // Alerts for a new cheat-sheet edition.
        LabSheetAlerts.register(this, flutterEngine.dartExecutor.binaryMessenger)
        // The reader keeps the screen on while a work is open, as the native app does.
        val screen = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "work.nextline.tegnal/screen")
        screenChannel = screen
        screen.setMethodCallHandler { call, result ->
            when (call.method) {
                // Video mode chooses a picture size and whether preview clips play by the connection and the battery.
                "network" -> {
                    val connectivity = getSystemService(ConnectivityManager::class.java)
                    val saver = Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
                        connectivity?.restrictBackgroundStatus == ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED
                    result.success(mapOf(
                        "metered" to (connectivity?.isActiveNetworkMetered ?: false),
                        "constrained" to saver,
                        "lowPower" to (getSystemService(PowerManager::class.java)?.isPowerSaveMode ?: false),
                    ))
                }
                // Video mode's Picture in Picture, only while its setting is on.
                "pictureInPictureSupported" -> result.success(pictureInPictureSupported())
                "armPictureInPicture" -> {
                    pictureInPictureArmed = call.argument<Boolean>("armed") == true
                    val width = call.argument<Int>("width") ?: 16
                    val height = call.argument<Int>("height") ?: 9
                    if (width > 0 && height > 0) pictureInPictureAspect = Rational(width, height)
                    result.success(null)
                }
                "enterPictureInPicture" -> result.success(enterPictureInPicture())
                "keepAwake" -> {
                    if (call.arguments == true) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(null)
                }
                // Settings shows the installed version name, as the native app shows its bundle version.
                "version" -> result.success(packageManager.getPackageInfo(packageName, 0).versionName)
                // The build number (versionCode), which the backup before an update compares as well.
                "build" -> result.success(buildNumber())
                // Names this device in backup files, as the native app uses the device's name.
                "deviceName" -> result.success(listOf(Build.MANUFACTURER, Build.MODEL).filter { it.isNotBlank() }.joinToString(" "))
                // Website sign-in reads the identity cookies the page set, then clears the web session,
                // as the native sign-in uses a private, non-persistent store.
                "cookies" -> result.success(CookieManager.getInstance().getCookie(call.argument<String>("url")))
                "clearCookies" -> CookieManager.getInstance().removeAllCookies { result.success(it) }
                // The image viewer shares a post's page address through the system share sheet.
                "share" -> {
                    val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, call.argument<String>("text"))
                    startActivity(Intent.createChooser(send, null))
                    result.success(null)
                }
                // A Recap card goes to the system share sheet, as the native ShareLink offers it.
                "shareImage" -> shareImage(call.argument<String>("path"), call.argument<String>("title"), result)
                // Google Play's in-app rating prompt. Play decides whether it shows; the result says only that the flow ended.
                "requestReview" -> {
                    val manager = ReviewManagerFactory.create(this)
                    manager.requestReviewFlow().addOnCompleteListener { request ->
                        if (request.isSuccessful) manager.launchReviewFlow(this, request.result).addOnCompleteListener { result.success(true) }
                        else result.success(false)
                    }
                }
                // `TimeZone.current.identifier`: taste statistics divide days in this zone.
                "timeZone" -> result.success(java.util.TimeZone.getDefault().id)
                // The home scene stays silent while the user is already listening to something.
                "musicActive" -> result.success((getSystemService(AUDIO_SERVICE) as AudioManager).isMusicActive)
                else -> result.notImplemented()
            }
        }
        // Flutter reports when the launch picture is on screen.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "work.nextline.tegnal/privacy").setMethodCallHandler { call, result ->
            when (call.method) {
                // "Block Screenshots and Recording": the window is left out of captures and recordings.
                "secure" -> {
                    if (call.arguments == true) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    result.success(null)
                }
                // The HTTP proxy the current network names, which dart:io does not read on its own.
                "proxy" -> {
                    val proxy = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) getSystemService(ConnectivityManager::class.java)?.defaultProxy else null
                    result.success(proxy?.takeIf { !it.host.isNullOrEmpty() && it.port > 0 }?.let {
                        mapOf("host" to it.host, "port" to it.port, "exclusions" to (it.exclusionList?.toList() ?: emptyList<String>()))
                    })
                }
                // Web pages go through the app's own proxy (the port), or the system's route again (null).
                "webProxy" -> {
                    val port = call.arguments as? Int
                    if (!WebViewFeature.isFeatureSupported(WebViewFeature.PROXY_OVERRIDE)) result.success(false)
                    else {
                        val done = Runnable { result.success(true) }
                        if (port == null) ProxyController.getInstance().clearProxyOverride({ it.run() }, done)
                        else ProxyController.getInstance().setProxyOverride(
                            ProxyConfig.Builder().addProxyRule("127.0.0.1:$port", ProxyConfig.MATCH_HTTPS).addDirect().build(), { it.run() }, done)
                    }
                }
                // App lock: only offered when the device itself has a screen lock.
                "canAuthenticate" -> result.success(getSystemService(KeyguardManager::class.java)?.isKeyguardSecure == true)
                "authenticate" -> authenticate(call.argument<String>("title") ?: "", call.argument<String>("subtitle"), result)
                // The home scene's still is on screen: the launch cover fades out.
                "launchReady" -> {
                    launchReady()
                    result.success(null)
                }
                // Screen comparison runs start without the cover, as the native UI tests do.
                "skipLaunchSplash" -> {
                    if (launchSplashPending) {
                        launchSplashPending = false
                        handler.removeCallbacks(launchTimeout)
                        privacyCover.hide(0L)
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        // Backups are saved and opened through the system document picker, so the app
        // needs no storage permission and the person chooses where files go.
        // The launcher icon bought in the shop, and when this install was made (the member badge).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "work.nextline.tegnal/icon").setMethodCallHandler { call, result ->
            when (call.method) {
                "current" -> result.success(AppIconSwitcher.wanted(applicationContext))
                "choose" -> result.success(AppIconSwitcher.choose(applicationContext, call.argument<String>("name") ?: "default"))
                "installTime" -> result.success(AppIconSwitcher.installTime(applicationContext))
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "work.nextline.tegnal/files").setMethodCallHandler { call, result ->
            when (call.method) {
                "createDocument" -> createDocument(call.argument<String>("name"), call.argument<String>("mimeType"), call.argument<String>("sourcePath"), result)
                "openDocument" -> openDocument(call.argument<List<String>>("mimeTypes"), result)
                // Downloads go where the Files app can open them without a storage permission.
                "downloadRoot" -> result.success(downloadRoot())
                "pickFolder" -> pickFolder(result)
                // Folders on this device read in place (LocalFolderFiles.kt), no storage permission.
                "pickFolderTree" -> pickFolderTree(result)
                "folderReadable" -> localFolders.run(result) { localFolders.readable(call.argument<String>("uri") ?: "") }
                "folderChildren" -> localFolders.run(result) { localFolders.children(call.argument<String>("uri") ?: "") }
                "folderRead" -> localFolders.run(result) { localFolders.read(call.argument<String>("uri") ?: "") }
                "folderThumbnail" -> localFolders.run(result) { localFolders.thumbnail(call.argument<String>("uri") ?: "", call.argument<Int>("maxPixel") ?: 480) }
                "folderImageSizes" -> localFolders.run(result) { localFolders.sizes(call.argument<List<String>>("uris") ?: emptyList()) }
                "releaseFolder" -> localFolders.run(result) { localFolders.release(call.argument<String>("uri") ?: ""); null }
                else -> result.notImplemented()
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun buildNumber(): String {
        val info = packageManager.getPackageInfo(packageName, 0)
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode.toString() else info.versionCode.toString()
    }

    private fun shareImage(path: String?, title: String?, result: MethodChannel.Result) {
        val shared = File(cacheDir, "shared").canonicalFile
        val file = path?.let { File(it).canonicalFile }
        if (file == null || !file.isFile || file.parentFile != shared) {
            result.error("invalid", "Only images in the shared cache folder can be shared.", null)
            return
        }
        val uri = androidx.core.content.FileProvider.getUriForFile(this, "$packageName.share", file)
        val send = Intent(Intent.ACTION_SEND)
            .setType("image/png")
            .putExtra(Intent.EXTRA_STREAM, uri)
            .putExtra(Intent.EXTRA_TITLE, title)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        // The preview in the share sheet reads the image through this grant as well.
        send.clipData = android.content.ClipData.newRawUri(title, uri)
        startActivity(Intent.createChooser(send, title))
        result.success(null)
    }

    private fun createDocument(name: String?, mimeType: String?, sourcePath: String?, result: MethodChannel.Result) {
        val source = sourcePath?.let(::File)
        if (name == null || source == null || !source.isFile) {
            result.error("invalid", "A file to save is required.", null)
            return
        }
        if (pendingCreate != null || pendingOpen != null) {
            result.error("busy", "Another document request is open.", null)
            return
        }
        pendingCreate = source to result
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType(mimeType ?: "application/json")
            .putExtra(Intent.EXTRA_TITLE, name)
        startActivityForResult(intent, CREATE_DOCUMENT)
    }

    /// Download/TEGNAL from Android 11, where an app may add files to the shared Download folder
    /// without a permission; before that, the app's own folder on shared storage, which file
    /// managers show under Android/data and which also needs no permission.
    private fun downloadRoot(): String? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            @Suppress("DEPRECATION")
            val shared = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), "TEGNAL")
            if (writable(shared)) return shared.absolutePath
        }
        val own = getExternalFilesDir(null)?.let { File(it, "TEGNAL") }
        return own?.takeIf(::writable)?.absolutePath
    }

    private fun writable(directory: File): Boolean = try {
        directory.mkdirs()
        val probe = File(directory, ".tegnal-" + UUID.randomUUID())
        probe.writeText("")
        probe.delete()
        true
    } catch (error: Exception) {
        false
    }

    /// The system folder picker. The folder comes back as a path on this device's shared storage,
    /// which Dart then tries writing to; other providers aren't folders the app can save into.
    private fun pickFolder(result: MethodChannel.Result) {
        if (pendingCreate != null || pendingOpen != null || pendingFolder != null) {
            result.error("busy", "Another document request is open.", null)
            return
        }
        pendingFolder = result
        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), PICK_FOLDER)
    }

    /// A folder to read in place: its tree address and name come back, its read grant kept.
    private fun pickFolderTree(result: MethodChannel.Result) {
        if (pendingCreate != null || pendingOpen != null || pendingFolder != null || pendingFolderTree != null) {
            result.error("busy", "Another document request is open.", null)
            return
        }
        pendingFolderTree = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        startActivityForResult(intent, PICK_FOLDER_TREE)
    }

    private fun folderPath(tree: Uri): String? {
        val id = DocumentsContract.getTreeDocumentId(tree) ?: return null
        if (id.startsWith("raw:")) return id.removePrefix("raw:")
        if (tree.authority != "com.android.externalstorage.documents") return null
        val volume = id.substringBefore(':')
        val relative = id.substringAfter(':', "")
        @Suppress("DEPRECATION")
        val base = if (volume.equals("primary", ignoreCase = true)) Environment.getExternalStorageDirectory() else File("/storage", volume)
        return if (relative.isEmpty()) base.absolutePath else File(base, relative).absolutePath
    }

    private fun openDocument(mimeTypes: List<String>?, result: MethodChannel.Result) {
        if (pendingCreate != null || pendingOpen != null) {
            result.error("busy", "Another document request is open.", null)
            return
        }
        pendingOpen = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
        if (!mimeTypes.isNullOrEmpty()) intent.putExtra(Intent.EXTRA_MIME_TYPES, mimeTypes.toTypedArray())
        startActivityForResult(intent, OPEN_DOCUMENT)
    }

    @Deprecated("Deprecated in Java")
    /// The device's own unlock: fingerprint, face or the screen lock. Android 10 and later show the
    /// system prompt; older versions show the screen lock confirmation.
    private fun authenticate(title: String, subtitle: String?, result: MethodChannel.Result) {
        if (pendingUnlock != null) { result.success(false); return }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val builder = BiometricPrompt.Builder(this).setTitle(title)
            if (!subtitle.isNullOrEmpty()) builder.setSubtitle(subtitle)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                builder.setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_WEAK or BiometricManager.Authenticators.DEVICE_CREDENTIAL)
            } else {
                @Suppress("DEPRECATION") builder.setDeviceCredentialAllowed(true)
            }
            pendingUnlock = result
            builder.build().authenticate(CancellationSignal(), mainExecutor, object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(authResult: BiometricPrompt.AuthenticationResult) { finishUnlock(true) }
                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) { finishUnlock(false) }
            })
            return
        }
        @Suppress("DEPRECATION")
        val intent = getSystemService(KeyguardManager::class.java)?.createConfirmDeviceCredentialIntent(title, subtitle)
        if (intent == null) { result.success(true); return }
        pendingUnlock = result
        @Suppress("DEPRECATION") startActivityForResult(intent, CONFIRM_CREDENTIAL)
    }

    private fun finishUnlock(passed: Boolean) {
        pendingUnlock?.success(passed)
        pendingUnlock = null
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == CONFIRM_CREDENTIAL) { finishUnlock(resultCode == Activity.RESULT_OK); return }
        when (requestCode) {
            CREATE_DOCUMENT -> {
                val (source, result) = pendingCreate ?: return
                pendingCreate = null
                val target = data?.data
                if (resultCode != Activity.RESULT_OK || target == null) {
                    result.success(false)
                    return
                }
                copyInBackground(result, { copy(source, target); true })
            }
            OPEN_DOCUMENT -> {
                val result = pendingOpen ?: return
                pendingOpen = null
                val uri = data?.data
                if (resultCode != Activity.RESULT_OK || uri == null) {
                    result.success(null)
                    return
                }
                copyInBackground(result, { copyToCache(uri) })
            }
            PICK_FOLDER -> {
                val result = pendingFolder ?: return
                pendingFolder = null
                val tree = data?.data
                if (resultCode != Activity.RESULT_OK || tree == null) {
                    result.success(null)
                    return
                }
                val path = folderPath(tree)
                if (path == null) result.error("unsupported", "This folder isn't on this device's storage.", null)
                else result.success(mapOf("path" to path, "name" to File(path).name))
            }
            PICK_FOLDER_TREE -> {
                val result = pendingFolderTree ?: return
                pendingFolderTree = null
                val tree = data?.data
                if (resultCode != Activity.RESULT_OK || tree == null) {
                    result.success(null)
                    return
                }
                localFolders.run(result) { localFolders.keep(tree) }
            }
            else -> super.onActivityResult(requestCode, resultCode, data)
        }
    }

    private fun copyInBackground(result: MethodChannel.Result, work: () -> Any?) {
        Thread {
            try {
                val value = work()
                runOnUiThread { result.success(value) }
            } catch (error: Exception) {
                runOnUiThread { result.error("io", error.localizedMessage ?: error.toString(), null) }
            }
        }.start()
    }

    private fun copy(source: File, target: Uri) {
        val output = contentResolver.openOutputStream(target, "wt") ?: throw IllegalStateException("Unable to write the document.")
        output.use { stream -> source.inputStream().use { it.copyTo(stream) } }
    }

    /// The picked document, copied into the cache so Dart reads an ordinary file.
    private fun copyToCache(uri: Uri): String {
        val name = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0) else null
        }?.replace(Regex("[^A-Za-z0-9._-]"), "_") ?: "document"
        val directory = File(cacheDir, "documents").apply { mkdirs() }
        val file = File(directory, UUID.randomUUID().toString() + "-" + name)
        val input = contentResolver.openInputStream(uri) ?: throw IllegalStateException("Unable to read the document.")
        input.use { stream -> file.outputStream().use { stream.copyTo(it) } }
        return file.absolutePath
    }

    private companion object {
        const val CREATE_DOCUMENT = 41001
        const val OPEN_DOCUMENT = 41002
        const val PICK_FOLDER = 41003
        const val CONFIRM_CREDENTIAL = 41004
        const val PICK_FOLDER_TREE = 41005

        /// The launch cover never stays longer than this after the Flutter UI is displayed.
        const val LAUNCH_TIMEOUT_MILLIS = 6000L
    }
}
