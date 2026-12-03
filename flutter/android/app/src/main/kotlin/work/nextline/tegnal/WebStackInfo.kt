package work.nextline.tegnal

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.webkit.WebSettings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * What the Dart side needs to name its browser honestly (`WebClient` in Dart): the version of the
 * Chromium network stack (Cronet) its requests will run on, and the system web view's own user agent.
 *
 * Cronet comes from Google Play services through the `cronet_http` plugin; its classes are only on
 * the runtime class path, so they are read by reflection. The provider is chosen the way
 * `CronetEngine.Builder` chooses it: enabled ones only, the Java fallback last, the newest version first.
 */
object WebStackInfo {
    private const val CHANNEL = "work.nextline.tegnal/web_stack"
    private const val FALLBACK = "Fallback-Cronet-Provider"
    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "info" -> {
                    // The web view's agent is read on the main thread, where its provider loads.
                    val webView = try { WebSettings.getDefaultUserAgent(app) } catch (_: Throwable) { null }
                    // Listing providers may ask Google Play services: off the main thread.
                    executor.execute {
                        val cronet = cronetProvider(app)
                        main.post {
                            result.success(mapOf(
                                "webViewUserAgent" to webView,
                                "cronetName" to cronet?.first,
                                "cronetVersion" to cronet?.second,
                            ))
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    /** The provider `CronetEngine.Builder` would use, as (name, version), or null when none is enabled. */
    private fun cronetProvider(context: Context): Pair<String, String>? = try {
        val type = Class.forName("org.chromium.net.CronetProvider")
        val providers = type.getMethod("getAllProviders", Context::class.java).invoke(null, context) as List<*>
        val name = type.getMethod("getName")
        val version = type.getMethod("getVersion")
        val enabled = type.getMethod("isEnabled")
        val usable = providers.filterNotNull()
            .filter { enabled.invoke(it) as Boolean }
            .map { (name.invoke(it) as String) to (version.invoke(it) as String) }
        if (usable.none { it.first != FALLBACK }) installPlayProvider(context)
        usable.sortedWith { a, b ->
            when {
                a.first == FALLBACK && b.first != FALLBACK -> 1
                b.first == FALLBACK && a.first != FALLBACK -> -1
                else -> -compareVersions(a.second, b.second)
            }
        }.firstOrNull { it.first != FALLBACK }
    } catch (_: Throwable) {
        null
    }

    /** Asks Google Play services to fetch its Cronet module, so a later launch has it. */
    private fun installPlayProvider(context: Context) {
        try {
            Class.forName("com.google.android.gms.net.CronetProviderInstaller")
                .getMethod("installProvider", Context::class.java)
                .invoke(null, context)
        } catch (_: Throwable) {
            // No Google Play services: the app keeps its own connections.
        }
    }

    private fun compareVersions(a: String, b: String): Int {
        val left = a.split('.')
        val right = b.split('.')
        for (index in 0 until minOf(left.size, right.size)) {
            val difference = (left[index].toIntOrNull() ?: 0).compareTo(right[index].toIntOrNull() ?: 0)
            if (difference != 0) return difference
        }
        return 0
    }
}
