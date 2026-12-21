package com.noryx.mobile.cloud

import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.Collections

/**
 * One-task, one-payload cloud-consent decision core.
 *
 * This pure JVM module does not make HTTP requests, hold API keys, sanitize
 * payloads, or replace Android UI/native transport controls. The Android
 * adapter must pass the exact bytes it is about to transmit to consume().
 * The supplied clock and request timestamps must share a monotonic time base;
 * Android integrations should use SystemClock.elapsedRealtime(), not wall time.
 */
class GeminiConsentGate(
    private val clock: () -> Long,
    private val random: SecureRandom = SecureRandom(),
) {
    enum class TaskType {
        SUMMARIZE,
        REASONING,
        TRANSLATE,
        DRAFT_TEXT,
        DOCUMENT_ANALYSIS,
        EMAIL_ANALYSIS,
        OTHER,
    }

    enum class DataCategory {
        COMMAND_TEXT,
        NOTE_CONTENT,
        EMAIL_CONTENT,
        CONTACT_DATA,
        DOCUMENT_CONTENT,
        SCREEN_CONTENT,
        DEVICE_DIAGNOSTICS,
        OTHER_USER_DATA,
    }

    enum class DecisionCode {
        PROMPT_REQUIRED,
        DENIED_CLOUD_DISABLED,
        DENIED_BACKGROUND_REQUEST,
        DENIED_NO_VALID_USER_INTENT,
        LOCAL_ROUTE_SUFFICIENT,
        DENIED_INVALID_REQUEST,
        DENIED_PAYLOAD_TOO_LARGE,
        DENIED_REQUEST_EXPIRED,
        DENIED_NOT_PENDING,
        DENIED_NOT_FOREGROUND_AT_APPROVAL,
        DENIED_USER_REJECTED,
        APPROVAL_ISSUED,
        AUTHORIZED_ONCE,
        DENIED_INVALID_RECEIPT,
        DENIED_RECEIPT_EXPIRED,
        DENIED_PAYLOAD_MISMATCH,
        DENIED_CLOUD_DISABLED_AT_SEND,
        DENIED_BACKGROUND_AT_SEND,
        DENIED_ALREADY_CONSUMED,
    }

    data class Request(
        val requestId: String,
        val taskType: TaskType,
        val modelId: String,
        val reasonLocalIsInsufficient: String,
        val contentDisclosure: String,
        val dataCategories: Set<DataCategory>,
        val includesPersonalData: Boolean,
        val payloadSha256: String,
        val payloadSizeBytes: Int,
        val createdAtEpochMs: Long,
        val appVisible: Boolean,
        val userInitiated: Boolean,
        val cloudEnabled: Boolean,
        val localCapabilityInsufficient: Boolean,
        val explicitlyRequestedGemini: Boolean,
    ) {
        override fun toString(): String = "GeminiConsentRequest(id=redacted, task=$taskType, model=$modelId, personalData=$includesPersonalData, payloadBytes=$payloadSizeBytes, payload=redacted, disclosure=redacted)"
    }

    data class Prompt(
        val requestId: String,
        val taskType: TaskType,
        val modelId: String,
        val reason: String,
        val contentDisclosure: String,
        val dataCategories: Set<DataCategory>,
        val includesPersonalData: Boolean,
        val payloadSha256Prefix: String,
        val payloadSizeBytes: Int,
        val expiresAtEpochMs: Long,
    ) {
        override fun toString(): String = "GeminiConsentPrompt(id=redacted, task=$taskType, model=$modelId, categories=$dataCategories, personalData=$includesPersonalData, payloadBytes=$payloadSizeBytes, content=redacted)"
    }

    data class Decision(
        val code: DecisionCode,
        val explanation: String,
        val prompt: Prompt? = null,
    )

    /** Opaque in-memory receipt; logs never expose its bearer token. */
    class Receipt internal constructor(internal val opaqueToken: String) {
        override fun toString(): String = "GeminiConsentReceipt(redacted)"
    }

    data class ApprovalResult(
        val code: DecisionCode,
        val explanation: String,
        val receipt: Receipt? = null,
    )

    /**
     * Frozen exact payload that passed the one-use consent check.
     * The adapter must stream this object to its HTTP body, not reuse the
     * caller-owned mutable ByteArray that was supplied to consume().
     */
    class AuthorizedCloudPayload private constructor(
        bytes: ByteArray,
        private val expiresAtEpochMs: Long,
        private val clock: () -> Long,
    ) {
        private val frozenBytes = bytes.copyOf()
        private var claimed = false
        val sizeBytes: Int get() = frozenBytes.size

        @Synchronized
        private fun claimForTransport(): ByteArray {
            check(clock() <= expiresAtEpochMs) { "Authorized payload has expired; request fresh consent" }
            check(!claimed) { "Authorized payload has already been consumed for transport" }
            claimed = true
            return frozenBytes.copyOf()
        }

        fun openStream(): InputStream = SinglePassInputStream(claimForTransport())
        fun writeTo(output: OutputStream) { output.write(claimForTransport()) }

        private class SinglePassInputStream(bytes: ByteArray) : InputStream() {
            private val buffer = bytes.copyOf()
            private var cursor = 0
            private var closed = false

            @Synchronized
            override fun read(): Int {
                ensureOpen()
                if (cursor >= buffer.size) return -1
                return buffer[cursor++].toInt() and 0xff
            }

            @Synchronized
            override fun read(target: ByteArray, offset: Int, length: Int): Int {
                if (offset < 0 || length < 0 || length > target.size - offset) {
                    throw IndexOutOfBoundsException("Invalid input buffer range")
                }
                ensureOpen()
                if (length == 0) return 0
                if (cursor >= buffer.size) return -1
                val count = minOf(length, buffer.size - cursor)
                System.arraycopy(buffer, cursor, target, offset, count)
                cursor += count
                return count
            }

            override fun markSupported(): Boolean = false

            override fun reset() {
                throw IOException("Authorized payload streams cannot be reset")
            }

            @Synchronized
            override fun close() {
                closed = true
            }

            private fun ensureOpen() {
                if (closed) throw IOException("Authorized payload stream is closed")
            }
        }
        override fun toString(): String = "AuthorizedCloudPayload(redacted, sizeBytes=$sizeBytes)"

        companion object {
            internal fun freeze(bytes: ByteArray, expiresAtEpochMs: Long, clock: () -> Long) =
                AuthorizedCloudPayload(bytes, expiresAtEpochMs, clock)
        }
    }

    data class ConsumptionResult(
        val code: DecisionCode,
        val authorizedPayload: AuthorizedCloudPayload? = null,
    ) {
        override fun toString(): String = "GeminiConsumptionResult(code=$code, payload=${authorizedPayload != null})"
    }

    private data class Pending(
        val request: Request,
        val expiresAtEpochMs: Long,
    )

    private val pending = linkedMapOf<String, Pending>()
    private val issued = linkedMapOf<String, Pending>()
    private val consumed = linkedSetOf<String>()

    @Synchronized
    fun prepare(request: Request): Decision {
        val now = clock()
        prune(now)
        if (!request.cloudEnabled) {
            return Decision(DecisionCode.DENIED_CLOUD_DISABLED, "Cloud inference is disabled in settings.")
        }
        if (!request.userInitiated || !request.appVisible) {
            return Decision(DecisionCode.DENIED_BACKGROUND_REQUEST, "A cloud request must originate from an explicit action in a visible NORYX activity.")
        }
        if (!request.localCapabilityInsufficient && !request.explicitlyRequestedGemini) {
            return Decision(DecisionCode.LOCAL_ROUTE_SUFFICIENT, "Local capability is sufficient and Gemini was not explicitly requested; remain local.")
        }
        if (request.payloadSizeBytes > MAX_PAYLOAD_BYTES) {
            return Decision(DecisionCode.DENIED_PAYLOAD_TOO_LARGE, "The outbound cloud payload exceeds the configured per-task size limit.")
        }
        if (!valid(request) || now < 0L || request.createdAtEpochMs < 0L || request.createdAtEpochMs > now ||
            now - request.createdAtEpochMs > REQUEST_TTL_MS || request.createdAtEpochMs > Long.MAX_VALUE - REQUEST_TTL_MS) {
            return Decision(DecisionCode.DENIED_INVALID_REQUEST, "The consent request is malformed or stale.")
        }
        if (pending.size + issued.size >= MAX_ACTIVE_RECEIPTS) {
            return Decision(DecisionCode.DENIED_INVALID_REQUEST, "Too many active cloud-consent requests; complete or expire an existing task first.")
        }
        if (request.requestId in pending.values.map { it.request.requestId } ||
            request.requestId in issued.values.map { it.request.requestId }) {
            return Decision(DecisionCode.DENIED_INVALID_REQUEST, "Request identifiers must be unique within the process.")
        }
        val expiresAt = request.createdAtEpochMs + REQUEST_TTL_MS
        // Snapshot caller-owned collections before retaining or disclosing them.
        // Kotlin's read-only Set interface does not guarantee runtime immutability.
        val immutableCategories = Collections.unmodifiableSet(LinkedHashSet(request.dataCategories))
        val safeRequest = request.copy(dataCategories = immutableCategories)
        val item = Pending(safeRequest, expiresAt)
        pending[safeRequest.requestId] = item
        return Decision(
            DecisionCode.PROMPT_REQUIRED,
            "Display the task-specific disclosure and obtain a fresh explicit approval. No network request has been made.",
            Prompt(
                requestId = request.requestId,
                taskType = request.taskType,
                modelId = request.modelId,
                reason = request.reasonLocalIsInsufficient,
                contentDisclosure = request.contentDisclosure,
                dataCategories = immutableCategories,
                includesPersonalData = request.includesPersonalData,
                payloadSha256Prefix = request.payloadSha256.take(12),
                payloadSizeBytes = request.payloadSizeBytes,
                expiresAtEpochMs = expiresAt,
            ),
        )
    }

    @Synchronized
    fun approve(
        requestId: String,
        displayedPayloadSha256: String,
        userConfirmed: Boolean,
        appVisibleNow: Boolean,
    ): ApprovalResult {
        val item = pending[requestId]
            ?: return ApprovalResult(DecisionCode.DENIED_NOT_PENDING, "There is no current consent prompt for this task.")
        val now = clock()
        if (now > item.expiresAtEpochMs) {
            pending.remove(requestId)
            return ApprovalResult(DecisionCode.DENIED_REQUEST_EXPIRED, "The consent prompt expired; create a new task-specific request.")
        }
        if (!appVisibleNow) {
            return ApprovalResult(DecisionCode.DENIED_NOT_FOREGROUND_AT_APPROVAL, "Approval must be a deliberate action in a visible NORYX activity.")
        }
        if (!userConfirmed) {
            pending.remove(requestId)
            return ApprovalResult(DecisionCode.DENIED_USER_REJECTED, "The user declined cloud processing; no request was sent.")
        }
        if (!SHA256.matches(displayedPayloadSha256) ||
            !constantTimeHexEquals(item.request.payloadSha256, displayedPayloadSha256)) {
            pending.remove(requestId)
            return ApprovalResult(DecisionCode.DENIED_PAYLOAD_MISMATCH, "The disclosed payload changed; obtain fresh consent for the revised task.")
        }
        pending.remove(requestId)
        val tokenBytes = ByteArray(32).also(random::nextBytes)
        val token = Base64.getUrlEncoder().withoutPadding().encodeToString(tokenBytes)
        val receipt = Receipt(token)
        issued[token] = item
        return ApprovalResult(DecisionCode.APPROVAL_ISSUED, "Fresh approval was issued for one exact task payload; it is not blanket consent.", receipt)
    }

    /**
     * Must be called immediately before the single network transmission.
     * The receipt is consumed on the first attempt, including failed attempts.
     */
    @Synchronized
    fun consume(
        receipt: Receipt,
        requestId: String,
        exactPayloadBytes: ByteArray,
        cloudEnabledNow: Boolean,
        appVisibleNow: Boolean,
    ): ConsumptionResult {
        val token = receipt.opaqueToken
        if (token in consumed) return ConsumptionResult(DecisionCode.DENIED_ALREADY_CONSUMED)
        val item = issued.remove(token) ?: return ConsumptionResult(DecisionCode.DENIED_INVALID_RECEIPT)
        consumed.add(token)
        trimConsumed()
        val payloadSnapshot = exactPayloadBytes.copyOf()
        val now = clock()
        if (now > item.expiresAtEpochMs) return ConsumptionResult(DecisionCode.DENIED_RECEIPT_EXPIRED)
        if (!cloudEnabledNow) return ConsumptionResult(DecisionCode.DENIED_CLOUD_DISABLED_AT_SEND)
        if (!appVisibleNow) return ConsumptionResult(DecisionCode.DENIED_BACKGROUND_AT_SEND)
        if (requestId != item.request.requestId) return ConsumptionResult(DecisionCode.DENIED_INVALID_RECEIPT)
        if (payloadSnapshot.size > MAX_PAYLOAD_BYTES) return ConsumptionResult(DecisionCode.DENIED_PAYLOAD_TOO_LARGE)
        if (payloadSnapshot.size != item.request.payloadSizeBytes) return ConsumptionResult(DecisionCode.DENIED_PAYLOAD_MISMATCH)
        val actualDigest = sha256(payloadSnapshot)
        if (!constantTimeHexEquals(item.request.payloadSha256, actualDigest)) {
            return ConsumptionResult(DecisionCode.DENIED_PAYLOAD_MISMATCH)
        }
        return ConsumptionResult(
            DecisionCode.AUTHORIZED_ONCE,
            AuthorizedCloudPayload.freeze(payloadSnapshot, item.expiresAtEpochMs, clock),
        )
    }

    @Synchronized
    fun clearForProcessTeardown() {
        pending.clear()
        issued.clear()
        consumed.clear()
    }

    private fun prune(now: Long) {
        pending.entries.removeAll { now > it.value.expiresAtEpochMs }
        issued.entries.removeAll { now > it.value.expiresAtEpochMs }
    }

    private fun trimConsumed() {
        while (consumed.size > MAX_CONSUMED_TOKENS) consumed.remove(consumed.first())
    }

    private fun valid(request: Request): Boolean =
        request.requestId.isNotBlank() && request.requestId.length <= 96 &&
            MODEL_ID.matches(request.modelId) &&
            request.reasonLocalIsInsufficient.isNotBlank() && request.reasonLocalIsInsufficient.length <= 500 &&
            request.contentDisclosure.isNotBlank() && request.contentDisclosure.length <= 500 &&
            request.dataCategories.isNotEmpty() && request.dataCategories.size <= DataCategory.entries.size &&
            (request.includesPersonalData || request.dataCategories.none { it in PERSONAL_DATA_CATEGORIES }) &&
            request.payloadSizeBytes in 1..MAX_PAYLOAD_BYTES && SHA256.matches(request.payloadSha256)

    private fun sha256(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256")
        .digest(bytes).joinToString("") { "%02x".format(it) }

    private fun constantTimeHexEquals(left: String, right: String): Boolean =
        MessageDigest.isEqual(left.lowercase().toByteArray(Charsets.US_ASCII), right.lowercase().toByteArray(Charsets.US_ASCII))

    companion object {
        const val REQUEST_TTL_MS: Long = 120_000
        const val MAX_PAYLOAD_BYTES: Int = 10 * 1024 * 1024
        private const val MAX_ACTIVE_RECEIPTS = 32
        private const val MAX_CONSUMED_TOKENS = 256
        private val PERSONAL_DATA_CATEGORIES = setOf(
            DataCategory.NOTE_CONTENT,
            DataCategory.EMAIL_CONTENT,
            DataCategory.CONTACT_DATA,
            DataCategory.DOCUMENT_CONTENT,
            DataCategory.SCREEN_CONTENT,
            DataCategory.OTHER_USER_DATA,
        )
        private val SHA256 = Regex("^[a-fA-F0-9]{64}$")
        private val MODEL_ID = Regex("^[A-Za-z0-9._-]{1,96}$")

        fun sha256Of(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256")
            .digest(bytes).joinToString("") { "%02x".format(it) }
    }
}
