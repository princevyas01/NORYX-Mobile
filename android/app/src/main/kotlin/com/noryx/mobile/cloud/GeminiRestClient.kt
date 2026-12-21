package com.noryx.mobile.cloud

import com.noryx.mobile.cloud.GeminiConsentGate
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.URL
import java.security.MessageDigest
import javax.net.ssl.HttpsURLConnection

/**
 * Gemini Developer API transport with exact-payload, single-use consent.
 *
 * The caller must create the gate request from the exact UTF-8 JSON bytes and
 * show its full disclosure in a foreground confirmation UI. This transport
 * cannot make a request without consuming the resulting receipt.
 */
class GeminiRestClient(
    private val gate: GeminiConsentGate,
    private val vault: AndroidSecretVault,
    private val cloudEnabledNow: () -> Boolean,
    private val appVisibleNow: () -> Boolean,
) {
    data class GeminiTextResult(
        val text: String,
        val model: String,
        val httpStatus: Int,
    )

    fun storeApiKey(userProvidedKey: CharArray) {
        require(userProvidedKey.concatToString().matches(Regex("^[A-Za-z0-9_-]{20,512}$"))) {
            "The API key format is invalid"
        }
        vault.put(API_KEY_NAME, userProvidedKey)
    }

    fun hasApiKey(): Boolean = vault.get(API_KEY_NAME)?.also { it.fill('\u0000') } != null

    fun deleteApiKey(): Boolean = vault.delete(API_KEY_NAME)

    /**
     * Performs one HTTPS request. The consent receipt is consumed before the
     * HTTP body is opened; failures do not restore or reuse the receipt.
     */
    @Throws(GeminiTransportException::class)
    fun generateContent(
        request: GeminiConsentGate.Request,
        receipt: GeminiConsentGate.Receipt,
        exactJsonPayload: ByteArray,
    ): GeminiTextResult {
        require(request.modelId.matches(MODEL_ID))
        require(exactJsonPayload.size in 1..GeminiConsentGate.MAX_PAYLOAD_BYTES)
        require(MessageDigest.isEqual(
            GeminiConsentGate.sha256Of(exactJsonPayload).lowercase().toByteArray(Charsets.US_ASCII),
            request.payloadSha256.lowercase().toByteArray(Charsets.US_ASCII)
        )) { "Payload no longer matches the consent disclosure" }

        val keyChars = vault.get(API_KEY_NAME)
            ?: throw GeminiTransportException("Gemini API key is not configured", null)
        val apiKey = try {
            keyChars.concatToString()
        } finally {
            keyChars.fill('\u0000')
        }
        require(apiKey.matches(Regex("^[A-Za-z0-9_-]{20,512}$"))) {
            "Stored Gemini API key has an invalid format"
        }

        val consumed = gate.consume(
            receipt = receipt,
            requestId = request.requestId,
            exactPayloadBytes = exactJsonPayload,
            cloudEnabledNow = cloudEnabledNow(),
            appVisibleNow = appVisibleNow(),
        )
        val authorized = consumed.authorizedPayload
            ?: throw GeminiTransportException("Cloud consent check denied the request: ${consumed.code}", null)

        val connection = try {
            val endpoint = URL("$BASE_ENDPOINT/${request.modelId}:generateContent")
            (endpoint.openConnection() as HttpsURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                doOutput = true
                instanceFollowRedirects = false
                setRequestProperty("Content-Type", "application/json; charset=utf-8")
                setRequestProperty("Accept", "application/json")
                setRequestProperty("x-goog-api-key", apiKey)
                setFixedLengthStreamingMode(authorized.sizeBytes)
                outputStream.use { output ->
                    authorized.openStream().use { input -> input.copyTo(output, 8 * 1024) }
                }
            }
        } catch (failure: Exception) {
            throw GeminiTransportException("Gemini request could not be transmitted; consent was consumed", null, failure)
        } finally {
            // Minimize the lifetime of the immutable String reference as far as the JVM allows.
            // The key is never placed in a URL or log.
        }

        return connection.useConnection { conn ->
            val status = conn.responseCode
            if (status !in 200..299) {
                runCatching { conn.errorStream?.close() }
                throw GeminiTransportException("Gemini returned HTTP $status; response body was withheld", status)
            }
            val bytes = conn.inputStream.use { input ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(8 * 1024)
                var total = 0
                while (true) {
                    val n = input.read(buffer)
                    if (n < 0) break
                    total += n
                    if (total > MAX_RESPONSE_BYTES) {
                        throw GeminiTransportException("Gemini response exceeded the response limit", status)
                    }
                    out.write(buffer, 0, n)
                }
                out.toByteArray()
            }
            val json = try {
                JSONObject(bytes.toString(Charsets.UTF_8))
            } catch (failure: Exception) {
                throw GeminiTransportException("Gemini response was not valid JSON", status, failure)
            }
            val candidates = json.optJSONArray("candidates")
                ?: throw GeminiTransportException("Gemini response contained no candidate array", status)
            val candidate = candidates.optJSONObject(0)
                ?: throw GeminiTransportException("Gemini returned no candidate", status)
            val parts = candidate.optJSONObject("content")?.optJSONArray("parts")
                ?: throw GeminiTransportException("Gemini candidate contained no text parts", status)
            val text = buildString {
                for (index in 0 until parts.length()) {
                    val part = parts.optJSONObject(index) ?: continue
                    val segment = part.optString("text", "")
                    if (segment.isNotBlank()) {
                        if (isNotEmpty()) append('\n')
                        append(segment)
                    }
                }
            }.trim()
            if (text.isEmpty()) throw GeminiTransportException("Gemini returned no text content", status)
            GeminiTextResult(text, request.modelId, status)
        }
    }

    private inline fun <T> HttpsURLConnection.useConnection(block: (HttpsURLConnection) -> T): T {
        try {
            return block(this)
        } finally {
            disconnect()
        }
    }

    class GeminiTransportException(
        message: String,
        val httpStatus: Int?,
        cause: Throwable? = null,
    ) : Exception(message, cause)

    companion object {
        private const val API_KEY_NAME = "gemini_api_key"
        private const val BASE_ENDPOINT = "https://generativelanguage.googleapis.com/v1beta/models"
        private const val CONNECT_TIMEOUT_MS = 15_000
        private const val READ_TIMEOUT_MS = 90_000
        private const val MAX_RESPONSE_BYTES = 1_500_000
        private val MODEL_ID = Regex("^[A-Za-z0-9._-]{1,96}$")
    }
}
