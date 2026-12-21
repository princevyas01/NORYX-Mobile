package com.noryx.mobile.speaker

import android.content.Context
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Flutter bridge for M011 owner speaker personalization profile storage.
 *
 * SECURITY INVARIANT: Speaker matching is low-trust personalization only.
 * It NEVER authenticates the owner or authorizes any consequential action.
 * Real embedding extraction requires a validated local speaker model imported
 * by the user; this bridge never generates mock embeddings or scores.
 */
class NoryxSpeakerBridge : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var appContext: Context? = null
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val context = appContext ?: return result.error("DETACHED", "Speaker bridge detached", null)
        try {
            val store = EncryptedSpeakerProfileStore(context)
            when (call.method) {
                "status" -> {
                    val ids = store.listProfileIds()
                    result.success(
                        mapOf(
                            "encryptedStoreReady" to true,
                            "profileCount" to ids.size,
                            "embeddingEngineAttached" to (NoryxSpeakerHooks.embeddingEngine != null),
                            "mayAuthorizeAction" to false,
                            "encryption" to "AndroidKeyStore AES-256-GCM per profile",
                        )
                    )
                }
                "listProfiles" -> result.success(store.listProfileIds())
                "deleteProfile" -> {
                    val id = call.argument<String>("profileId")
                        ?: return result.error("INVALID_ID", "profileId is required", null)
                    result.success(store.delete(id))
                }
                "deleteAllProfiles" -> result.success(store.deleteAll())
                else -> result.notImplemented()
            }
        } catch (failure: Exception) {
            result.error("SPEAKER_STORE_ERROR", failure.javaClass.simpleName, null)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        appContext = null
    }

    companion object {
        const val CHANNEL = "com.noryx.mobile/speaker"
    }
}

object NoryxSpeakerHooks {
    @Volatile var embeddingEngine: SpeakerProfileService.SpeakerEmbeddingEngine? = null
}
