package com.noryx.mobile.cloud

import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import javax.net.ssl.HttpsURLConnection

/**
 * Gmail REST adapter. OAuth is deliberately injected: an Android OAuth/
 * Credential Manager implementation must obtain user consent for the exact
 * narrow scopes before supplying an access token.
 *
 * This class can search/read mail and create drafts. Sending is exposed only
 * through sendAuthorizedDraftAction(), which accepts the exact one-use action
 * object already consumed by ActionAuthorizationPolicy in the native router.
 */
class GmailRestClient(
    private val tokenProvider: GmailAccessTokenProvider,
) {
    interface GmailAccessTokenProvider {
        /**
         * Return a short-lived OAuth access token only when all requested scopes
         * have been granted by the signed-in user. Never return an API key.
         */
        fun accessToken(requiredScopes: Set<String>): String

        /** Called after an HTTP 401 so the next request cannot reuse a bad token. */
        fun invalidateAccessToken(token: String) = Unit
    }

    data class MessageSummary(
        val id: String,
        val threadId: String,
        val snippet: String,
    )

    data class MessageContent(
        val id: String,
        val threadId: String,
        val from: String,
        val to: String,
        val subject: String,
        val date: String,
        val plainTextBody: String,
        val labels: List<String>,
    )

    data class DraftCreated(val draftId: String, val messageId: String)

    fun searchMessages(query: String, maxResults: Int = 25): List<MessageSummary> {
        require(query.isNotBlank() && query.length <= 500)
        require(maxResults in 1..100)
        val url = "$BASE/users/me/messages?q=${encode(query)}&maxResults=$maxResults"
        val json = getJson(url, READ_SCOPES)
        val items = json.optJSONArray("messages") ?: JSONArray()
        return buildList {
            for (index in 0 until items.length()) {
                val item = items.optJSONObject(index) ?: continue
                val id = item.optString("id")
                if (id.isNotBlank()) {
                    add(
                        MessageSummary(
                            id = id,
                            threadId = item.optString("threadId"),
                            snippet = item.optString("snippet"),
                        )
                    )
                }
            }
        }
    }

    fun getMessage(messageId: String): MessageContent {
        require(MESSAGE_ID.matches(messageId))
        val json = getJson("$BASE/users/me/messages/${encode(messageId)}?format=full", READ_SCOPES)
        val payload = json.optJSONObject("payload") ?: JSONObject()
        val headers = payload.optJSONArray("headers") ?: JSONArray()
        fun header(name: String): String {
            for (i in 0 until headers.length()) {
                val item = headers.optJSONObject(i) ?: continue
                if (item.optString("name").equals(name, ignoreCase = true)) {
                    return item.optString("value")
                }
            }
            return ""
        }
        val body = extractPlainText(payload)
        return MessageContent(
            id = json.optString("id"),
            threadId = json.optString("threadId"),
            from = header("From"),
            to = header("To"),
            subject = header("Subject"),
            date = header("Date"),
            plainTextBody = body,
            labels = json.optJSONArray("labelIds").toStringList(),
        )
    }

    fun createDraft(
        to: String,
        subject: String,
        body: String,
    ): DraftCreated {
        require(EMAIL.matches(to) && !containsHeaderBreak(to))
        require(subject.length <= 200 && !containsHeaderBreak(subject))
        require(body.length <= MAX_DRAFT_BODY_CHARS)
        val mime = buildString {
            append("To: ").append(to).append("\r\n")
            append("Subject: ").append(encodeSubject(subject)).append("\r\n")
            append("MIME-Version: 1.0\r\n")
            append("Content-Type: text/plain; charset=UTF-8\r\n")
            append("Content-Transfer-Encoding: base64\r\n")
            append("\r\n")
            append(java.util.Base64.getMimeEncoder(76, "\r\n".toByteArray())
                .encodeToString(body.toByteArray(Charsets.UTF_8)))
            append("\r\n")
        }.toByteArray(Charsets.UTF_8)
        val encoded = java.util.Base64.getUrlEncoder().withoutPadding().encodeToString(mime)
        val request = JSONObject().put("message", JSONObject().put("raw", encoded)).toString()
            .toByteArray(Charsets.UTF_8)
        val response = postJson("$BASE/users/me/drafts", request, DRAFT_SCOPES)
        return DraftCreated(
            draftId = response.optString("id").takeIf { it.isNotBlank() }
                ?: error("Gmail did not return a draft ID"),
            messageId = response.optJSONObject("message")?.optString("id").orEmpty(),
        )
    }

    /**
     * This method must be called only by AndroidActionRouter after it consumed
     * an AuthorizedActionPayload that originated from ActionKind.SEND_EMAIL.
     * It re-fetches the draft and verifies the raw RFC822 hash before sending.
     */
    fun sendAuthorizedDraftAction(action: JSONObject): String {
        require(action.optString("kind") == "SEND_EMAIL")
        require(action.optString("provider") == "GMAIL")
        val draftId = action.getString("draftId")
        val expectedRawHash = action.getString("draftRawSha256").lowercase()
        require(DRAFT_ID.matches(draftId) && SHA256.matches(expectedRawHash))

        val current = getJson(
            "$BASE/users/me/drafts/${encode(draftId)}?format=raw",
            DRAFT_SCOPES,
        )
        val raw = current.optJSONObject("message")?.optString("raw").orEmpty()
        require(raw.isNotBlank()) { "Draft has no raw message" }
        val rawBytes = try {
            java.util.Base64.getUrlDecoder().decode(raw)
        } catch (failure: Exception) {
            throw IllegalStateException("Gmail draft raw content is malformed", failure)
        }
        val actualHash = sha256(rawBytes)
        rawBytes.fill(0)
        require(constantTimeEquals(actualHash, expectedRawHash)) {
            "Draft content changed after confirmation; create a new confirmation"
        }

        val body = JSONObject().put("id", draftId).toString().toByteArray(Charsets.UTF_8)
        val response = try {
            postJson("$BASE/users/me/drafts/send", body, DRAFT_SCOPES)
        } catch (failure: GmailApiException) {
            // 5xx can occur after the remote service has accepted the operation.
            // Never retry automatically or suggest an immediate resend.
            if (failure.status >= 500 || failure.status == 408) {
                throw GmailSendOutcomeUnknownException(
                    "Gmail did not confirm whether the message was sent. Check Sent before retrying.",
                    failure,
                )
            }
            throw failure
        } catch (failure: Exception) {
            // A transport loss or malformed success response can happen after dispatch.
            throw GmailSendOutcomeUnknownException(
                "Gmail did not confirm whether the message was sent. Check Sent before retrying.",
                failure,
            )
        }
        return response.optString("id").takeIf { it.isNotBlank() }
            ?: throw GmailSendOutcomeUnknownException(
                "Gmail accepted the send request but returned no message ID. Check Sent before retrying.",
                null,
            )
    }

    private fun getJson(url: String, scopes: Set<String>): JSONObject =
        requestJson("GET", url, null, scopes)

    private fun postJson(url: String, body: ByteArray, scopes: Set<String>): JSONObject =
        requestJson("POST", url, body, scopes)

    private fun requestJson(
        method: String,
        url: String,
        body: ByteArray?,
        scopes: Set<String>,
    ): JSONObject {
        val token = tokenProvider.accessToken(scopes)
        require(token.isNotBlank() && token.length <= 8_192)
        val connection = URL(url).openConnection() as HttpsURLConnection
        try {
            connection.requestMethod = method
            connection.connectTimeout = CONNECT_TIMEOUT_MS
            connection.readTimeout = READ_TIMEOUT_MS
            connection.instanceFollowRedirects = false
            connection.setRequestProperty("Authorization", "Bearer $token")
            connection.setRequestProperty("Accept", "application/json")
            if (body != null) {
                connection.doOutput = true
                connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                connection.setFixedLengthStreamingMode(body.size)
                connection.outputStream.use { it.write(body) }
            }

            val code = connection.responseCode
            if (code !in 200..299) {
                runCatching { connection.errorStream?.close() }
                val apiFailure = GmailApiException(
                    "Gmail returned HTTP $code; response body withheld",
                    code,
                )
                if (code == 401) {
                    try {
                        tokenProvider.invalidateAccessToken(token)
                    } catch (invalidationFailure: Exception) {
                        apiFailure.addSuppressed(invalidationFailure)
                    }
                }
                throw apiFailure
            }
            val responseBytes = connection.inputStream.use { input ->
                val output = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(8 * 1024)
                var total = 0
                while (true) {
                    val n = input.read(buffer)
                    if (n < 0) break
                    total += n
                    if (total > MAX_RESPONSE_BYTES) {
                        throw GmailApiException(
                            "Gmail response exceeded the size limit",
                            code,
                        )
                    }
                    output.write(buffer, 0, n)
                }
                output.toByteArray()
            }
            return JSONObject(responseBytes.toString(Charsets.UTF_8))
        } finally {
            connection.disconnect()
        }
    }

    private fun extractPlainText(part: JSONObject): String {
        val mime = part.optString("mimeType").lowercase()
        val bodyData = part.optJSONObject("body")?.optString("data").orEmpty()
        if (mime == "text/plain" && bodyData.isNotBlank()) {
            val bytes = java.util.Base64.getUrlDecoder().decode(bodyData)
            require(bytes.size <= MAX_MESSAGE_BODY_BYTES)
            return bytes.toString(Charsets.UTF_8)
        }
        val parts = part.optJSONArray("parts") ?: return ""
        val output = StringBuilder()
        for (index in 0 until parts.length()) {
            val child = parts.optJSONObject(index) ?: continue
            if (child.optString("mimeType").equals("text/plain", true) ||
                child.optJSONArray("parts") != null
            ) {
                val text = extractPlainText(child)
                if (text.isNotBlank()) {
                    if (output.isNotEmpty()) output.append('\n')
                    output.append(text)
                }
            }
        }
        require(output.length <= MAX_MESSAGE_BODY_BYTES)
        return output.toString()
    }

    private fun JSONArray?.toStringList(): List<String> {
        if (this == null) return emptyList()
        return buildList {
            for (i in 0 until length()) {
                val value = optString(i)
                if (value.isNotBlank()) add(value)
            }
        }
    }

    private fun encode(value: String): String = URLEncoder.encode(value, "UTF-8")
    private fun containsHeaderBreak(value: String) = value.contains('\r') || value.contains('\n')

    private fun encodeSubject(value: String): String =
        "=?UTF-8?B?${java.util.Base64.getEncoder().encodeToString(value.toByteArray(Charsets.UTF_8))}?="

    private fun sha256(bytes: ByteArray) =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun constantTimeEquals(a: String, b: String): Boolean =
        MessageDigest.isEqual(a.toByteArray(Charsets.US_ASCII), b.toByteArray(Charsets.US_ASCII))

    class GmailApiException(message: String, val status: Int) : Exception(message)

    class GmailSendOutcomeUnknownException(
        message: String,
        cause: Throwable?,
    ) : Exception(message, cause)

    companion object {
        private const val BASE = "https://gmail.googleapis.com/gmail/v1"
        const val SCOPE_GMAIL_READONLY = "https://www.googleapis.com/auth/gmail.readonly"
        const val SCOPE_GMAIL_COMPOSE = "https://www.googleapis.com/auth/gmail.compose"
        private val READ_SCOPES = setOf(SCOPE_GMAIL_READONLY)
        private val DRAFT_SCOPES = setOf(SCOPE_GMAIL_COMPOSE)
        private const val CONNECT_TIMEOUT_MS = 15_000
        private const val READ_TIMEOUT_MS = 30_000
        private const val MAX_RESPONSE_BYTES = 5 * 1024 * 1024
        private const val MAX_MESSAGE_BODY_BYTES = 2 * 1024 * 1024
        private const val MAX_DRAFT_BODY_CHARS = 100_000
        private val MESSAGE_ID = Regex("^[A-Za-z0-9_-]{1,256}$")
        private val DRAFT_ID = Regex("^[A-Za-z0-9_-]{1,256}$")
        private val EMAIL = Regex("^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$")
        private val SHA256 = Regex("^[a-f0-9]{64}$")
    }
}
