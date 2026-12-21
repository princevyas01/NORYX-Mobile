package com.noryx.mobile.speaker

import java.security.MessageDigest
import java.util.UUID
import kotlin.math.sqrt

/**
 * Application-facing speaker enrollment/matching layer.
 *
 * The embedding engine is injected only after a separately validated model has
 * been selected. This class never records raw audio and never grants access,
 * authenticates identity, or authorizes an action.
 */
class SpeakerProfileService(
    private val store: EncryptedSpeakerProfileStore,
    private val engine: SpeakerEmbeddingEngine,
    private val engineId: String,
    private val modelSha256: String,
    private val validatedThreshold: Float,
    private val validationReportId: String,
) {
    interface SpeakerEmbeddingEngine {
        /** Must return a fixed-dimensional finite vector and must not retain audio. */
        fun embed(pcm16Mono: ShortArray, sampleRate: Int): FloatArray
    }

    data class MatchResult(
        val profileId: String?,
        val similarity: Float,
        val matchedForPersonalization: Boolean,
        val validationReportId: String,
    ) {
        /** This result is informational only. Never pass it to authorization code. */
        val mayAuthorizeAction: Boolean get() = false
    }

    init {
        require(engineId.isNotBlank() && engineId.length <= 96)
        require(modelSha256.matches(Regex("^[0-9a-f]{64}$")))
        require(validatedThreshold.isFinite() && validatedThreshold in -1f..1f)
        require(validationReportId.isNotBlank() && validationReportId.length <= 160)
    }

    @Synchronized
    fun enroll(explicitlyConfirmed: Boolean, pcm16Mono: ShortArray, sampleRate: Int = 16_000): String {
        check(explicitlyConfirmed) { "Speaker enrollment requires explicit user confirmation" }
        val embedding = validatedEmbedding(pcm16Mono, sampleRate)
        val id = UUID.randomUUID().toString()
        try {
            store.save(
                EncryptedSpeakerProfileStore.Profile(
                    profileId = id,
                    engineId = engineId,
                    modelSha256 = modelSha256,
                    createdAtEpochMs = System.currentTimeMillis(),
                    embedding = embedding,
                )
            )
            return id
        } finally {
            embedding.fill(0f)
        }
    }

    @Synchronized
    fun matchForPersonalization(pcm16Mono: ShortArray, sampleRate: Int = 16_000): MatchResult {
        val probe = validatedEmbedding(pcm16Mono, sampleRate)
        try {
            var bestId: String? = null
            var best = -1f
            for (id in store.listProfileIds()) {
                val profile = runCatching { store.load(id) }.getOrNull() ?: continue
                try {
                    if (profile.engineId != engineId || profile.modelSha256 != modelSha256) continue
                    if (profile.embedding.size != probe.size) continue
                    val score = cosine(profile.embedding, probe)
                    if (score > best) {
                        best = score
                        bestId = id
                    }
                } finally {
                    profile.embedding.fill(0f)
                }
            }
            return MatchResult(
                profileId = bestId,
                similarity = best.coerceIn(-1f, 1f),
                matchedForPersonalization = bestId != null && best >= validatedThreshold,
                validationReportId = validationReportId,
            )
        } finally {
            probe.fill(0f)
        }
    }

    @Synchronized
    fun delete(profileId: String): Boolean = store.delete(profileId)

    @Synchronized
    fun deleteAll(): Boolean = store.deleteAll()

    @Synchronized
    fun profiles(): List<String> = store.listProfileIds()

    private fun validatedEmbedding(audio: ShortArray, rate: Int): FloatArray {
        require(rate in 8_000..48_000)
        require(audio.size in rate / 2..(rate * 20)) { "Audio duration must be between 0.5 and 20 seconds" }
        val audioCopy = audio.copyOf()
        val result = try {
            engine.embed(audioCopy, rate)
        } finally {
            audioCopy.fill(0)
        }
        try {
            require(result.isNotEmpty() && result.size <= 8192)
            require(result.all(Float::isFinite)) { "Embedding contains non-finite values" }
            val norm = sqrt(result.sumOf { it.toDouble() * it.toDouble() })
            require(norm > 1e-8) { "Embedding norm is zero" }
            return FloatArray(result.size) { (result[it] / norm).toFloat() }
        } finally {
            result.fill(0f)
        }
    }

    private fun cosine(a: FloatArray, b: FloatArray): Float {
        require(a.size == b.size)
        val value = a.indices.sumOf { a[it].toDouble() * b[it].toDouble() }
        return value.toFloat().coerceIn(-1f, 1f)
    }
}
