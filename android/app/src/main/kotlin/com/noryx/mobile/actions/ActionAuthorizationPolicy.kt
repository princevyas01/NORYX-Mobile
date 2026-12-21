package com.noryx.mobile.actions

import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.Collections

/**
 * Exact-action confirmation policy for a validated, allowlisted native tool.
 *
 * This is a pure JVM decision core. It does not validate Android intents,
 * display UI, invoke BiometricPrompt, create Keystore keys, or execute tools.
 * The native adapter must verify the authentication-per-use Keystore
 * signature before constructing DeviceAuthProof. The policy clock, request
 * creation time and authentication timestamp must share a monotonic time base;
 * Android integrations should use SystemClock.elapsedRealtime(), not wall time.
 */
class ActionAuthorizationPolicy(
    private val clock: () -> Long,
    private val random: SecureRandom = SecureRandom(),
) {
    enum class ActionKind {
        OPEN_APP,
        READ_SCREEN,
        READ_DEVICE_STATUS,
        CREATE_NOTE,
        SEARCH_NOTES,
        CREATE_REMINDER,
        READ_CONTACTS,
        DIAL_CONTACT,
        DIRECT_CALL,
        SEND_MESSAGE,
        SEND_EMAIL,
        DELETE_DATA,
        MODIFY_SECURITY,
        CHANGE_SYSTEM_SETTING,
        PAYMENT,
        UNKNOWN,
    }

    enum class Risk { LOW, CONSEQUENTIAL, CRITICAL }

    enum class Route {
        INTERNAL_ALLOWLISTED_TOOL,
        ANDROID_ACTION_DIALER,
        ANDROID_DIRECT_CALL,
        UNSUPPORTED,
    }

    enum class Code {
        READY_LOW_RISK,
        CONFIRMATION_REQUIRED,
        DENIED_NOT_ALLOWLISTED,
        DENIED_BACKGROUND_ORIGIN,
        DENIED_UNSUPPORTED_ACTION,
        DENIED_PAYMENT_NOT_SUPPORTED,
        DENIED_INVALID_ACTION,
        DENIED_ACTION_EXPIRED,
        DENIED_NOT_PENDING,
        DENIED_NOT_FOREGROUND,
        DENIED_USER_CANCELLED,
        DENIED_ACTION_CHANGED,
        DENIED_DIRECT_CALL_DISABLED,
        DENIED_CALL_PERMISSION,
        DENIED_DEVICE_AUTH_REQUIRED,
        DENIED_DEVICE_AUTH_MISMATCH,
        DENIED_DEVICE_AUTH_STALE,
        PERMIT_ISSUED,
        EXECUTION_PERMITTED_ONCE,
        DENIED_INVALID_PERMIT,
        DENIED_PERMIT_EXPIRED,
        DENIED_PAYLOAD_CHANGED,
        DENIED_NOT_ALLOWLISTED_AT_EXECUTION,
        DENIED_ALREADY_CONSUMED,
    }

    class Request internal constructor(
        val actionId: String,
        val kind: ActionKind,
        canonicalPayload: ByteArray,
        val preview: String,
        val createdAtEpochMs: Long,
        val userInitiated: Boolean,
        val appVisible: Boolean,
        val toolAllowlisted: Boolean,
        val directCallPermissionGranted: Boolean,
    ) {
        private val canonicalPayloadSnapshot = canonicalPayload.copyOf()
        internal val canonicalPayloadLength = canonicalPayloadSnapshot.size
        internal val payloadDigest = sha256(canonicalPayloadSnapshot)
        internal fun canonicalPayloadCopy(): ByteArray = canonicalPayloadSnapshot.copyOf()
        override fun toString(): String = "ActionRequest(actionId=redacted, kind=$kind, payload=redacted)"
    }

    data class Config(
        val allowDirectCall: Boolean = false,
        val additionalDeviceAuthFor: Set<ActionKind> = emptySet(),
    )

    data class DeviceAuthProof internal constructor(
        internal val actionDigest: String,
        internal val authenticatedAtEpochMs: Long,
        internal val perUseKeystoreSignatureVerified: Boolean,
    ) {
        override fun toString(): String = "DeviceAuthProof(redacted)"
    }

    class Permit internal constructor(internal val opaqueToken: String) {
        override fun toString(): String = "NoryxActionPermit(redacted)"
    }

    /**
     * Frozen exact action bytes that passed the one-use execution check.
     * The native adapter must execute from this object, never from the
     * caller-owned ByteArray supplied to consume().
     */
    class AuthorizedActionPayload private constructor(
        bytes: ByteArray,
        private val expiresAtEpochMs: Long,
        private val clock: () -> Long,
    ) {
        private val frozenBytes = bytes.copyOf()
        private var claimed = false
        val sizeBytes: Int get() = frozenBytes.size

        @Synchronized
        private fun claimForTransport(): ByteArray {
            check(clock() <= expiresAtEpochMs) { "Authorized payload has expired; create a new action authorization" }
            check(!claimed) { "Authorized payload has already been consumed for execution" }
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
        override fun toString(): String = "AuthorizedActionPayload(redacted, sizeBytes=$sizeBytes)"

        companion object {
            internal fun freeze(bytes: ByteArray, expiresAtEpochMs: Long, clock: () -> Long) =
                AuthorizedActionPayload(bytes, expiresAtEpochMs, clock)
        }
    }

    data class ConsumptionResult(
        val code: Code,
        val authorizedPayload: AuthorizedActionPayload? = null,
    ) {
        override fun toString(): String = "ActionConsumptionResult(code=$code, payload=${authorizedPayload != null})"
    }

    data class Plan(
        val code: Code,
        val explanation: String,
        val actionId: String,
        val risk: Risk,
        val route: Route,
        val preview: String? = null,
        val payloadSha256Prefix: String? = null,
        val expiresAtEpochMs: Long? = null,
        val permit: Permit? = null,
        val requiresDeviceAuthentication: Boolean = false,
    ) {
        override fun toString(): String = "ActionPlan(code=$code, actionId=redacted, risk=$risk, route=$route, preview=redacted, permit=${permit != null})"
    }

    private data class Stored(
        val request: Request,
        val config: Config,
        val expiresAtEpochMs: Long,
    )

    private val pending = linkedMapOf<String, Stored>()
    private val permits = linkedMapOf<String, Stored>()
    private val consumed = linkedSetOf<String>()

    /** Call only after the upstream tool schema/allowlist has validated this immutable action. */
    @Synchronized
    fun begin(request: Request, config: Config = Config()): Plan {
        val now = clock()
        prune(now)
        val risk = riskOf(request.kind)
        val route = routeOf(request.kind)
        // Do not retain caller-owned mutable policy sets across the confirm flow.
        val safeConfig = Config(
            allowDirectCall = config.allowDirectCall,
            additionalDeviceAuthFor = Collections.unmodifiableSet(LinkedHashSet(config.additionalDeviceAuthFor)),
        )
        if (!request.toolAllowlisted) return denied(Code.DENIED_NOT_ALLOWLISTED, "The tool is not in the application allowlist.", request, risk, route)
        if (!request.userInitiated || !request.appVisible) return denied(Code.DENIED_BACKGROUND_ORIGIN, "Actions must originate from a user request in a visible NORYX activity.", request, risk, route)
        if (now < 0L || request.createdAtEpochMs < 0L || request.createdAtEpochMs > now || now - request.createdAtEpochMs > ACTION_TTL_MS ||
            request.createdAtEpochMs > Long.MAX_VALUE - ACTION_TTL_MS || request.actionId.isBlank() || request.actionId.length > 96 || request.preview.isBlank() || request.preview.length > 500 ||
            request.canonicalPayloadLength <= 0 || request.canonicalPayloadLength > MAX_PAYLOAD_BYTES) {
            return denied(Code.DENIED_INVALID_ACTION, "The action descriptor is invalid or stale.", request, risk, route)
        }
        if (request.kind == ActionKind.PAYMENT) return denied(Code.DENIED_PAYMENT_NOT_SUPPORTED, "NORYX does not execute or authorize payment transactions; open the relevant app manually.", request, risk, Route.UNSUPPORTED)
        if (request.kind == ActionKind.UNKNOWN) return denied(Code.DENIED_UNSUPPORTED_ACTION, "Unknown action kinds cannot be executed.", request, risk, Route.UNSUPPORTED)
        if (request.actionId in pending || pending.values.any { it.request.actionId == request.actionId } || permits.values.any { it.request.actionId == request.actionId }) {
            return denied(Code.DENIED_INVALID_ACTION, "The action identifier is already active.", request, risk, route)
        }
        if (pending.size + permits.size >= MAX_PENDING_ACTIONS) {
            return denied(Code.DENIED_INVALID_ACTION, "Too many active action permits or confirmations; complete or expire an existing action first.", request, risk, route)
        }
        if (request.kind == ActionKind.DIRECT_CALL) {
            if (!safeConfig.allowDirectCall) return denied(Code.DENIED_DIRECT_CALL_DISABLED, "Direct calling is disabled; use the Android dialer flow instead.", request, risk, route)
            if (!request.directCallPermissionGranted) return denied(Code.DENIED_CALL_PERMISSION, "CALL_PHONE is not granted; no call will be placed.", request, risk, route)
        }
        val expiresAt = request.createdAtEpochMs + ACTION_TTL_MS
        val stored = Stored(request, safeConfig, expiresAt)
        if (risk == Risk.LOW && !requiresDeviceAuthentication(request.kind, safeConfig)) {
            val permit = issue(stored)
            return Plan(Code.READY_LOW_RISK, "Low-risk allowlisted action is ready; consume the exact action permit once.", request.actionId, risk, route, request.preview, request.payloadDigest.take(12), expiresAt, permit)
        }
        pending[request.actionId] = stored
        val deviceAuth = requiresDeviceAuthentication(request.kind, safeConfig)
        return Plan(
            Code.CONFIRMATION_REQUIRED,
            "Show the exact action preview and recipient/target. Require an explicit confirmation; do not infer confirmation from voice similarity.",
            request.actionId, risk, route, request.preview, request.payloadDigest.take(12), expiresAt,
            requiresDeviceAuthentication = deviceAuth,
        )
    }

    @Synchronized
    fun confirm(
        actionId: String,
        displayedPayloadSha256: String,
        userConfirmed: Boolean,
        appVisibleNow: Boolean,
        deviceAuthProof: DeviceAuthProof? = null,
    ): Plan {
        val stored = pending[actionId]
            ?: return emptyDenied(Code.DENIED_NOT_PENDING, "There is no pending confirmation for this action.", actionId)
        val now = clock()
        if (now > stored.expiresAtEpochMs) {
            pending.remove(actionId)
            return emptyDenied(Code.DENIED_ACTION_EXPIRED, "The confirmation expired; create a new action intent.", actionId)
        }
        if (!appVisibleNow) return emptyDenied(Code.DENIED_NOT_FOREGROUND, "Confirmation must occur in a visible NORYX activity.", actionId)
        if (!userConfirmed) {
            pending.remove(actionId)
            return emptyDenied(Code.DENIED_USER_CANCELLED, "The owner cancelled the action; nothing was executed.", actionId)
        }
        val request = stored.request
        if (!SHA256.matches(displayedPayloadSha256) || !constantTimeHexEquals(request.payloadDigest, displayedPayloadSha256)) {
            pending.remove(actionId)
            return denied(Code.DENIED_ACTION_CHANGED, "The action changed after preview; it must be reviewed again.", request, riskOf(request.kind), routeOf(request.kind))
        }
        if (requiresDeviceAuthentication(request.kind, stored.config)) {
            if (deviceAuthProof == null || !deviceAuthProof.perUseKeystoreSignatureVerified) {
                return denied(Code.DENIED_DEVICE_AUTH_REQUIRED, "This action requires a verified authentication-per-use Keystore proof.", request, riskOf(request.kind), routeOf(request.kind))
            }
            if (!constantTimeHexEquals(request.payloadDigest, deviceAuthProof.actionDigest)) {
                pending.remove(actionId)
                return denied(Code.DENIED_DEVICE_AUTH_MISMATCH, "Device authentication was not bound to this exact action.", request, riskOf(request.kind), routeOf(request.kind))
            }
            if (deviceAuthProof.authenticatedAtEpochMs > now || now - deviceAuthProof.authenticatedAtEpochMs > DEVICE_AUTH_TTL_MS ||
                deviceAuthProof.authenticatedAtEpochMs < request.createdAtEpochMs) {
                pending.remove(actionId)
                return denied(Code.DENIED_DEVICE_AUTH_STALE, "The device-authentication proof is stale or predates this action.", request, riskOf(request.kind), routeOf(request.kind))
            }
        }
        pending.remove(actionId)
        val permit = issue(stored)
        return Plan(Code.PERMIT_ISSUED, "Explicit confirmation is bound to the exact action and is one-use only.", actionId, riskOf(request.kind), routeOf(request.kind), request.preview, request.payloadDigest.take(12), stored.expiresAtEpochMs, permit)
    }

    /** Consume immediately before the adapter invokes the allowlisted native action. */
    @Synchronized
    fun consume(
        permit: Permit,
        currentCanonicalPayload: ByteArray,
        appVisibleNow: Boolean,
        toolStillAllowlisted: Boolean,
        directCallPermissionGrantedNow: Boolean,
    ): ConsumptionResult {
        val token = permit.opaqueToken
        if (token in consumed) return ConsumptionResult(Code.DENIED_ALREADY_CONSUMED)
        val stored = permits.remove(token) ?: return ConsumptionResult(Code.DENIED_INVALID_PERMIT)
        consumed.add(token)
        trimConsumed()
        val now = clock()
        if (now > stored.expiresAtEpochMs) return ConsumptionResult(Code.DENIED_PERMIT_EXPIRED)
        if (!appVisibleNow) return ConsumptionResult(Code.DENIED_NOT_FOREGROUND)
        if (!toolStillAllowlisted || !stored.request.toolAllowlisted) return ConsumptionResult(Code.DENIED_NOT_ALLOWLISTED_AT_EXECUTION)
        if (stored.request.kind == ActionKind.DIRECT_CALL && !directCallPermissionGrantedNow) return ConsumptionResult(Code.DENIED_CALL_PERMISSION)
        val suppliedSnapshot = currentCanonicalPayload.copyOf()
        if (suppliedSnapshot.size > MAX_PAYLOAD_BYTES ||
            !constantTimeHexEquals(stored.request.payloadDigest, sha256(suppliedSnapshot))) {
            return ConsumptionResult(Code.DENIED_PAYLOAD_CHANGED)
        }
        return ConsumptionResult(
            Code.EXECUTION_PERMITTED_ONCE,
            AuthorizedActionPayload.freeze(stored.request.canonicalPayloadCopy(), stored.expiresAtEpochMs, clock),
        )
    }

    @Synchronized
    fun cancel(actionId: String) {
        pending.remove(actionId)
    }

    /** Revoke a permit that was issued by begin()/confirm() but not consumed. */
    @Synchronized
    fun revoke(permit: Permit): Boolean = permits.remove(permit.opaqueToken) != null

    @Synchronized
    fun clearForProcessTeardown() {
        pending.clear()
        permits.clear()
        consumed.clear()
    }

    private fun issue(stored: Stored): Permit {
        val tokenBytes = ByteArray(32).also(random::nextBytes)
        val token = Base64.getUrlEncoder().withoutPadding().encodeToString(tokenBytes)
        permits[token] = stored
        return Permit(token)
    }

    private fun prune(now: Long) {
        pending.entries.removeAll { now > it.value.expiresAtEpochMs }
        permits.entries.removeAll { now > it.value.expiresAtEpochMs }
    }

    private fun trimConsumed() {
        while (consumed.size > MAX_CONSUMED_TOKENS) consumed.remove(consumed.first())
    }

    private fun denied(code: Code, message: String, request: Request, risk: Risk, route: Route) =
        Plan(code, message, request.actionId, risk, route)

    private fun emptyDenied(code: Code, message: String, actionId: String) =
        Plan(code, message, actionId, Risk.CRITICAL, Route.UNSUPPORTED)

    companion object {
        const val ACTION_TTL_MS: Long = 60_000
        const val DEVICE_AUTH_TTL_MS: Long = 30_000
        const val MAX_PAYLOAD_BYTES: Int = 64 * 1024
        const val MAX_PENDING_ACTIONS: Int = 32
        private const val MAX_CONSUMED_TOKENS = 256
        private val SHA256 = Regex("^[a-fA-F0-9]{64}$")

        private fun requiresDeviceAuthentication(kind: ActionKind, config: Config): Boolean =
            kind == ActionKind.DELETE_DATA || kind == ActionKind.MODIFY_SECURITY || kind in config.additionalDeviceAuthFor

        private fun riskOf(kind: ActionKind): Risk = when (kind) {
            ActionKind.OPEN_APP, ActionKind.READ_SCREEN, ActionKind.READ_DEVICE_STATUS,
            ActionKind.CREATE_NOTE, ActionKind.SEARCH_NOTES, ActionKind.CREATE_REMINDER,
            ActionKind.READ_CONTACTS -> Risk.LOW
            ActionKind.DIAL_CONTACT, ActionKind.SEND_MESSAGE, ActionKind.SEND_EMAIL,
            ActionKind.CHANGE_SYSTEM_SETTING, ActionKind.DIRECT_CALL -> Risk.CONSEQUENTIAL
            ActionKind.DELETE_DATA, ActionKind.MODIFY_SECURITY, ActionKind.PAYMENT,
            ActionKind.UNKNOWN -> Risk.CRITICAL
        }

        private fun routeOf(kind: ActionKind): Route = when (kind) {
            ActionKind.DIAL_CONTACT -> Route.ANDROID_ACTION_DIALER
            ActionKind.DIRECT_CALL -> Route.ANDROID_DIRECT_CALL
            ActionKind.PAYMENT, ActionKind.UNKNOWN -> Route.UNSUPPORTED
            else -> Route.INTERNAL_ALLOWLISTED_TOOL
        }

        private fun sha256(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256")
            .digest(bytes).joinToString("") { "%02x".format(it) }

        private fun constantTimeHexEquals(left: String, right: String): Boolean =
            MessageDigest.isEqual(left.lowercase().toByteArray(Charsets.US_ASCII), right.lowercase().toByteArray(Charsets.US_ASCII))
    }

    /** Factory used only after the upstream action schema and allowlist validators succeed. */
    internal fun createValidatedRequest(
        actionId: String,
        kind: ActionKind,
        canonicalPayload: ByteArray,
        preview: String,
        userInitiated: Boolean,
        appVisible: Boolean,
        toolAllowlisted: Boolean,
        directCallPermissionGranted: Boolean = false,
    ): Request = Request(actionId, kind, canonicalPayload.copyOf(), preview, clock(), userInitiated, appVisible, toolAllowlisted, directCallPermissionGranted)

    /** Native adapter calls this only after BiometricPrompt + auth-per-use Keystore signing succeeds. */
    internal fun deviceAuthProofForAdapter(actionDigest: String, perUseKeystoreSignatureVerified: Boolean): DeviceAuthProof =
        DeviceAuthProof(actionDigest, clock(), perUseKeystoreSignatureVerified)
}
