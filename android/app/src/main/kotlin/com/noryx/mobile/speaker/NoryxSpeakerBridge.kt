package com.noryx.mobile.speaker

import android.content.Context
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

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
                "saveProfile" -> {
                    val engineId = call.argument<String>("engineId")?.trim().orEmpty()
                    val modelSha256 = call.argument<String>("modelSha256")?.trim()?.lowercase().orEmpty()
                    val rawEmbedding = call.argument<List<*>>("embedding")
                        ?: return result.error("INVALID_EMBEDDING", "embedding vector is required", null)
                    val floats = FloatArray(rawEmbedding.size) { idx ->
                        val v = (rawEmbedding[idx] as? Number)?.toFloat()
                            ?: return result.error("INVALID_EMBEDDING", "embedding element must be numeric", null)
                        if (!v.isFinite()) return result.error("INVALID_EMBEDDING", "embedding contains non-finite value", null)
                        v
                    }
                    val profileId = UUID.randomUUID().toString()
                    try {
                        store.save(
                            EncryptedSpeakerProfileStore.Profile(
                                profileId = profileId,
                                engineId = engineId,
                                modelSha256 = modelSha256,
                                createdAtEpochMs = System.currentTimeMillis(),
                                embedding = floats,
                            )
                        )
                    } finally {
                        floats.fill(0f)
                    }
                    result.success(profileId)
                }
                "loadProfiles" -> {
                    val entries = store.listProfileIds().mapNotNull { id ->
                        runCatching { store.load(id) }.getOrNull()?.let { profile ->
                            val out = mapOf(
                                "profileId" to profile.profileId,
                                "engineId" to profile.engineId,
                                "modelSha256" to profile.modelSha256,
                                "createdAtEpochMs" to profile.createdAtEpochMs,
                                "embedding" to profile.embedding.map { it.toDouble() },
                            )
                            profile.embedding.fill(0f)
                            out
                        }
                    }
                    result.success(entries)
                }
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
