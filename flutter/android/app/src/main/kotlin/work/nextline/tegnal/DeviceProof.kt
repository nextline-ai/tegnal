package work.nextline.tegnal

import android.content.Context
import android.provider.Settings
import android.util.Base64
import com.google.android.play.core.integrity.IntegrityManagerFactory
import com.google.android.play.core.integrity.StandardIntegrityManager.PrepareIntegrityTokenRequest
import com.google.android.play.core.integrity.StandardIntegrityManager.StandardIntegrityTokenProvider
import com.google.android.play.core.integrity.StandardIntegrityManager.StandardIntegrityTokenRequest
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.security.MessageDigest

/**
 * Device proof for AI translation pages (docs/features/cloud-translation.md, 2026-12-06 (d)): a Play Integrity
 * token (standard request) saying this is the app from Google Play on a real device, bound to the server's one-time
 * challenge and to a mark of this device. The mark is SHA-256 of ANDROID_ID, which stays across reinstalls of the
 * same app (it changes on a factory reset); Play Integrity's own device recall is not used.
 *
 * `prove({challenge, cloudProject})` answers `{token, hardware}`: the request hash is
 * base64url(SHA-256("challenge|hardware")), as the server computes it.
 */
object DeviceProof {
    private var provider: StandardIntegrityTokenProvider? = null
    private var providerProject = 0L

    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "work.nextline.tegnal/deviceProof").setMethodCallHandler { call, result ->
            when (call.method) {
                "prove" -> {
                    val challenge = call.argument<String>("challenge")
                    val project = call.argument<Number>("cloudProject")?.toLong()
                    if (challenge.isNullOrEmpty() || project == null || project <= 0) {
                        result.error("arguments", "challenge and cloudProject are needed", null)
                        return@setMethodCallHandler
                    }
                    val hardware = hardware(app)
                    val hash = Base64.encodeToString(sha256("$challenge|$hardware"), Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
                    withProvider(app, project, { error -> result.error("integrity", error.message, null) }) { ready ->
                        ready.request(StandardIntegrityTokenRequest.builder().setRequestHash(hash).build())
                            .addOnSuccessListener { token -> result.success(mapOf("token" to token.token(), "hardware" to hardware)) }
                            .addOnFailureListener { error ->
                                // A provider kept too long expires; the next proof prepares a new one.
                                provider = null
                                result.error("integrity", error.message, null)
                            }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun withProvider(context: Context, project: Long, failed: (Exception) -> Unit, ready: (StandardIntegrityTokenProvider) -> Unit) {
        provider?.takeIf { providerProject == project }?.let { return ready(it) }
        IntegrityManagerFactory.createStandard(context)
            .prepareIntegrityToken(PrepareIntegrityTokenRequest.builder().setCloudProjectNumber(project).build())
            .addOnSuccessListener { made ->
                provider = made
                providerProject = project
                ready(made)
            }
            .addOnFailureListener { failed(it) }
    }

    private fun hardware(context: Context): String {
        val id = Settings.Secure.getString(context.contentResolver, Settings.Secure.ANDROID_ID) ?: ""
        return sha256(id).joinToString("") { "%02x".format(it) }
    }

    private fun sha256(text: String): ByteArray = MessageDigest.getInstance("SHA-256").digest(text.toByteArray(Charsets.UTF_8))
}
