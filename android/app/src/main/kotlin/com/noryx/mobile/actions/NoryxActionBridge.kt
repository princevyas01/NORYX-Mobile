package com.noryx.mobile.actions

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import android.os.SystemClock
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import org.json.JSONObject
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Flutter-facing confirmation gate for AndroidActionRouter.
 *
 * Every request is converted to one canonical JSON byte string inside the
 * native process. The digest shown by Flutter must match that exact payload.
 * All actions require a visible-screen user confirmation; higher-risk actions
 * additionally require authentication-per-use biometric proof.
 */
class NoryxActionBridge : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {
    private data class Prepared(
        val kind: ActionAuthorizationPolicy.ActionKind,
        val bytes: ByteArray,
        val preview: String,
        val digest: String,
        val plan: ActionAuthorizationPolicy.Plan,
    )

    private data class PendingPermission(
        val feature: String,
        val permission: String,
        val result: MethodChannel.Result,
    )

    private var appContext: Context? = null
    @Volatile private var activity: Activity? = null
    private var channel: MethodChannel? = null
    private var activityBinding: ActivityPluginBinding? = null
    private val pendingPermissions = linkedMapOf<Int, PendingPermission>()
    private var nextPermissionRequestCode = FIRST_PERMISSION_REQUEST_CODE
    private val permissionResultListener = PluginRegistry.RequestPermissionsResultListener {
            requestCode, permissions, grantResults ->
        handlePermissionResult(requestCode, permissions, grantResults)
    }
    private val policy = ActionAuthorizationPolicy(clock = { SystemClock.elapsedRealtime() })
    private val prepared = linkedMapOf<String, Prepared>()
    private val signer = BiometricPerUseSigner()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val actionExecutor = Executors.newSingleThreadExecutor { Thread(it, "NoryxAndroidActions").apply { isDaemon = true } }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "prepareAction" -> prepare(call, result)
            "confirmAction" -> confirm(call, result)
            "cancelAction" -> {
                val id = call.argument<String>("actionId")
                    ?: return result.error("INVALID_ACTION", "actionId is required", null)
                val removed = synchronized(prepared) { prepared.remove(id) }
                removed?.bytes?.fill(0)
                removed?.plan?.permit?.let { policy.revoke(it) }
                policy.cancel(id)
                result.success(true)
            }
            "searchContacts" -> searchContacts(call, result)
            "requestActionPermission" -> requestActionPermission(call, result)
            "openPermissionSettings" -> openPermissionSettings(result)
            else -> result.notImplemented()
        }
    }

    private fun prepare(call: MethodCall, result: MethodChannel.Result) {
        val current = visibleActivity()
            ?: return result.error("NOT_VISIBLE", "Actions must start from a visible NORYX screen", null)
        val payloadText = call.argument<String>("payloadJson")
            ?: return result.error("INVALID_PAYLOAD", "payloadJson is required", null)
        val preview = call.argument<String>("preview")
            ?.takeIf { it.isNotBlank() && it.length <= 500 }
            ?: return result.error("INVALID_PREVIEW", "A concise action preview is required", null)
        val kind = runCatching {
            ActionAuthorizationPolicy.ActionKind.valueOf(
                call.argument<String>("kind") ?: error("kind is required")
            )
        }.getOrElse {
            return result.error("INVALID_KIND", "Unsupported action kind", null)
        }

        val bytes = try {
            JSONObject(payloadText).toString().toByteArray(Charsets.UTF_8)
        } catch (_: Exception) {
            return result.error("INVALID_PAYLOAD", "Payload must be a JSON object", null)
        }
        if (bytes.isEmpty() || bytes.size > ActionAuthorizationPolicy.MAX_PAYLOAD_BYTES) {
            bytes.fill(0)
            return result.error("PAYLOAD_SIZE", "Action payload is too large", null)
        }
        val payloadObject = JSONObject(bytes.toString(Charsets.UTF_8))
        val nativeKind = payloadObject.optString("kind")
        if (!kindMatches(kind, nativeKind)) {
            bytes.fill(0)
            return result.error("KIND_MISMATCH", "Action kind does not match the canonical payload", null)
        }

        val digest = sha256(bytes)
        val actionId = UUID.randomUUID().toString()
        val request = ActionAuthorizationPolicy.Request(
            actionId = actionId,
            kind = kind,
            canonicalPayload = bytes,
            preview = preview,
            createdAtEpochMs = SystemClock.elapsedRealtime(),
            userInitiated = true,
            appVisible = current.hasWindowFocus() && !current.isFinishing,
            toolAllowlisted = kind in SUPPORTED_KINDS,
            directCallPermissionGranted = false,
        )
        val plan = policy.begin(request)
        if (plan.permit == null && plan.code != ActionAuthorizationPolicy.Code.CONFIRMATION_REQUIRED) {
            bytes.fill(0)
            return result.success(plan.toMap(digest))
        }
        synchronized(prepared) {
            if (prepared.size >= MAX_PREPARED) {
                bytes.fill(0)
                plan.permit?.let { policy.cancel(actionId) }
                return result.error("TOO_MANY_ACTIONS", "Finish or cancel a pending action first", null)
            }
            prepared[actionId] = Prepared(kind, bytes, preview, digest, plan)
        }
        result.success(plan.toMap(digest))
    }

    private fun confirm(call: MethodCall, result: MethodChannel.Result) {
        val current = visibleActivity()
            ?: return result.error("NOT_VISIBLE", "Confirmations require a visible NORYX screen", null)
        val actionId = call.argument<String>("actionId")
            ?: return result.error("INVALID_ACTION", "actionId is required", null)
        val displayedDigest = call.argument<String>("payloadSha256")
            ?: return result.error("MISSING_DIGEST", "Displayed action digest is required", null)
        val userConfirmed = call.argument<Boolean>("confirmed") ?: false
        val item = synchronized(prepared) { prepared[actionId] }
            ?: return result.error("NOT_PENDING", "Action expired, was cancelled, or was already consumed", null)

        if (!userConfirmed) {
            val removed = synchronized(prepared) { prepared.remove(actionId) }
            removed?.bytes?.fill(0)
            removed?.plan?.permit?.let { policy.revoke(it) }
            policy.cancel(actionId)
            result.success(mapOf("executed" to false, "decision" to "USER_CANCELLED"))
            return
        }
        if (!displayedDigest.equals(item.digest, ignoreCase = true)) {
            val removed = synchronized(prepared) { prepared.remove(actionId) }
            removed?.bytes?.fill(0)
            removed?.plan?.permit?.let { policy.revoke(it) }
            policy.cancel(actionId)
            return result.error("ACTION_CHANGED", "Action changed after the preview. Review it again.", null)
        }

        val requiresBiometric = item.plan.requiresDeviceAuthentication
        if (requiresBiometric) {
            // AndroidX BiometricPrompt is hosted by FragmentActivity. The app must
            // use FlutterFragmentActivity for this plugin path; fail closed rather
            // than silently downgrading to a non-cryptographic confirmation.
            val biometricHost = current as? FragmentActivity
                ?: run {
                    val removed = synchronized(prepared) { prepared.remove(actionId) }
                    removed?.bytes?.fill(0)
                    removed?.plan?.permit?.let { policy.revoke(it) }
                    policy.cancel(actionId)
                    return result.error(
                        "BIOMETRIC_HOST_UNSUPPORTED",
                        "This action requires a FlutterFragmentActivity host for secure device authentication",
                        null,
                    )
                }
            signer.authenticate(biometricHost, policy, item.digest) { proof, error ->
                if (proof == null) {
                    val removed = synchronized(prepared) { prepared.remove(actionId) }
                    removed?.bytes?.fill(0)
                    removed?.plan?.permit?.let { policy.revoke(it) }
                    policy.cancel(actionId)
                    result.error("DEVICE_AUTH_FAILED", error ?: "Authentication failed", null)
                } else {
                    executePrepared(current, actionId, item, displayedDigest, proof, result)
                }
            }
        } else {
            executePrepared(current, actionId, item, displayedDigest, null, result)
        }
    }

    private fun executePrepared(
        current: Activity,
        actionId: String,
        item: Prepared,
        displayedDigest: String,
        proof: ActionAuthorizationPolicy.DeviceAuthProof?,
        result: MethodChannel.Result,
    ) {
        var permitForCleanup: ActionAuthorizationPolicy.Permit? = item.plan.permit
        var dispatched = false
        try {
            if (!current.hasWindowFocus() || current.isFinishing || current.isDestroyed) {
                error("Activity is no longer visible")
            }
            val permit = item.plan.permit ?: run {
                val confirmed = policy.confirm(
                    actionId = actionId,
                    displayedPayloadSha256 = displayedDigest,
                    userConfirmed = true,
                    appVisibleNow = true,
                    deviceAuthProof = proof,
                )
                confirmed.permit ?: error(confirmed.explanation)
            }
            permitForCleanup = permit
            val consumed = policy.consume(
                permit = permit,
                currentCanonicalPayload = item.bytes,
                appVisibleNow = current.hasWindowFocus() && !current.isFinishing && !current.isDestroyed,
                toolStillAllowlisted = item.kind in SUPPORTED_KINDS,
                directCallPermissionGrantedNow = false,
            )
            if (consumed.code != ActionAuthorizationPolicy.Code.EXECUTION_PERMITTED_ONCE) {
                error("Action permit rejected: ${consumed.code}")
            }
            permitForCleanup = null // consume() removed the one-use permit.
            val router = NoryxActionBridgeHooks.routerFactory
                ?.invoke(appContext ?: error("Application context is detached"))
                ?: error("Action router has not been connected by the authentic application")
            val actionPayload = consumed.authorizedPayload ?: error("Authorized payload is missing")

            // Provider calls, contact queries, alarm/database work and action dispatch
            // must not block Flutter's UI thread.
            actionExecutor.execute {
                try {
                    val actionResult = router.executeOnce(actionPayload)
                    mainHandler.post { result.success(actionResult.toMap()) }
                } catch (failure: Throwable) {
                    mainHandler.post {
                        result.error("ACTION_EXECUTION_FAILED", failure.message ?: failure.javaClass.simpleName, null)
                    }
                } finally {
                    item.bytes.fill(0)
                    synchronized(prepared) { prepared.remove(actionId) }
                }
            }
            dispatched = true
        } catch (failure: Throwable) {
            result.error("ACTION_EXECUTION_FAILED", failure.message ?: failure.javaClass.simpleName, null)
        } finally {
            permitForCleanup?.let { policy.revoke(it) }
            if (!dispatched) {
                item.bytes.fill(0)
                synchronized(prepared) { prepared.remove(actionId) }
            }
        }
    }

    /**
     * Requests only permissions tied to an explicit user-selected action.
     * Flutter must display a rationale when status=needs_rationale, then retry
     * with rationaleAcknowledged=true. No arbitrary Android permission string
     * is accepted from Dart.
     */
    private fun requestActionPermission(call: MethodCall, result: MethodChannel.Result) {
        val current = visibleActivity()
            ?: return result.error("NOT_VISIBLE", "Permission requests require a visible NORYX screen", null)
        val feature = call.argument<String>("feature")
            ?: return result.error("INVALID_PERMISSION_FEATURE", "feature is required", null)
        val permission = when (feature) {
            "contacts" -> Manifest.permission.READ_CONTACTS
            "torch" -> Manifest.permission.CAMERA
            else -> return result.error("UNSUPPORTED_PERMISSION_FEATURE", "Unsupported permission feature", null)
        }
        val context = appContext
            ?: return result.error("DETACHED", "Bridge detached", null)
        if (ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED) {
            context.getSharedPreferences(PERMISSION_PREFS, Context.MODE_PRIVATE)
                .edit().remove("request_count:$feature").apply()
            result.success(mapOf("status" to "granted", "feature" to feature))
            return
        }

        @Suppress("DEPRECATION")
        val declared = runCatching {
            current.packageManager.getPackageInfo(current.packageName, PackageManager.GET_PERMISSIONS)
                .requestedPermissions?.contains(permission) == true
        }.getOrDefault(false)
        if (!declared) {
            result.success(mapOf(
                "status" to "manifest_missing",
                "feature" to feature,
                "requiredPermission" to permission,
            ))
            return
        }

        val preferences = context.getSharedPreferences(PERMISSION_PREFS, Context.MODE_PRIVATE)
        val requestCount = preferences.getInt("request_count:$feature", 0)
        val showRationale = ActivityCompat.shouldShowRequestPermissionRationale(current, permission)
        val rationaleAcknowledged = call.argument<Boolean>("rationaleAcknowledged") ?: false
        // A false rationale flag on a first-ever request does not prove that
        // the user permanently denied the permission. The bridge instead limits
        // itself to two system requests, then requires the user to use Settings.
        if (requestCount >= MAX_PERMISSION_REQUESTS) {
            result.success(mapOf("status" to "settings_required", "feature" to feature))
            return
        }
        if (showRationale && !rationaleAcknowledged) {
            result.success(mapOf("status" to "needs_rationale", "feature" to feature))
            return
        }

        if (activityBinding == null) {
            return result.error("ACTIVITY_UNAVAILABLE", "Permission request host is unavailable", null)
        }
        val requestCode = synchronized(pendingPermissions) {
            if (pendingPermissions.values.any { it.permission == permission }) {
                return result.error("PERMISSION_REQUEST_PENDING", "A request for this permission is already pending", null)
            }
            var candidate = nextPermissionRequestCode
            while (candidate in pendingPermissions) {
                candidate += 1
                if (candidate > LAST_PERMISSION_REQUEST_CODE) candidate = FIRST_PERMISSION_REQUEST_CODE
            }
            nextPermissionRequestCode =
                if (candidate >= LAST_PERMISSION_REQUEST_CODE) FIRST_PERMISSION_REQUEST_CODE else candidate + 1
            pendingPermissions[candidate] = PendingPermission(feature, permission, result)
            candidate
        }
        preferences.edit().putInt("request_count:$feature", requestCount + 1).apply()
        try {
            ActivityCompat.requestPermissions(current, arrayOf(permission), requestCode)
        } catch (failure: RuntimeException) {
            synchronized(pendingPermissions) { pendingPermissions.remove(requestCode) }
            preferences.edit().putInt("request_count:$feature", requestCount).apply()
            result.error("PERMISSION_REQUEST_FAILED", failure.message ?: "Android rejected the permission request", null)
        }
    }

    private fun handlePermissionResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        val pending = synchronized(pendingPermissions) { pendingPermissions.remove(requestCode) }
            ?: return false
        val current = activity
        val exactResult = permissions.size == 1 &&
            permissions[0] == pending.permission &&
            grantResults.size == 1
        val granted = exactResult &&
            (grantResults[0] == PackageManager.PERMISSION_GRANTED ||
                (current != null && ContextCompat.checkSelfPermission(current, pending.permission) == PackageManager.PERMISSION_GRANTED))
        if (granted) {
            appContext?.getSharedPreferences(PERMISSION_PREFS, Context.MODE_PRIVATE)
                ?.edit()?.remove("request_count:${pending.feature}")?.apply()
        }
        val status = if (granted) {
            "granted"
        } else {
            val requestCount = appContext
                ?.getSharedPreferences(PERMISSION_PREFS, Context.MODE_PRIVATE)
                ?.getInt("request_count:${pending.feature}", 0) ?: 0
            if (requestCount < MAX_PERMISSION_REQUESTS) "denied_can_retry" else "settings_required"
        }
        pending.result.success(mapOf("status" to status, "feature" to pending.feature))
        return true
    }

    private fun openPermissionSettings(result: MethodChannel.Result) {
        val current = visibleActivity()
            ?: return result.error("NOT_VISIBLE", "Permission settings require a visible NORYX screen", null)
        try {
            current.startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", current.packageName, null))
            )
            result.success(true)
        } catch (failure: Exception) {
            result.error("SETTINGS_UNAVAILABLE", failure.message ?: "Unable to open app settings", null)
        }
    }

    private fun searchContacts(call: MethodCall, result: MethodChannel.Result) {
        val current = visibleActivity()
            ?: return result.error("NOT_VISIBLE", "Contact lookup requires a visible NORYX screen", null)
        val name = call.argument<String>("name")
            ?.takeIf { it.isNotBlank() && it.length <= 100 }
            ?: return result.error("INVALID_NAME", "Contact name is required", null)
        val context = appContext ?: return result.error("DETACHED", "Bridge detached", null)
        val router = NoryxActionBridgeHooks.routerFactory?.invoke(context)
            ?: return result.error("ROUTER_UNAVAILABLE", "Action router is not connected", null)
        actionExecutor.execute {
            try {
                val found = router.searchContacts(name)
                mainHandler.post { result.success(found.toMap()) }
            } catch (failure: Exception) {
                mainHandler.post { result.error("CONTACT_SEARCH_FAILED", failure.message, null) }
            }
        }
    }

    private fun visibleActivity(): Activity? =
        activity?.takeIf { !it.isFinishing && !it.isDestroyed && it.hasWindowFocus() }

    private fun kindMatches(kind: ActionAuthorizationPolicy.ActionKind, payloadKind: String): Boolean =
        when (kind) {
            ActionAuthorizationPolicy.ActionKind.OPEN_APP -> payloadKind == "OPEN_APP"
            ActionAuthorizationPolicy.ActionKind.DIAL_CONTACT -> payloadKind == "DIAL_CONTACT"
            ActionAuthorizationPolicy.ActionKind.SEND_MESSAGE -> payloadKind == "SEND_MESSAGE"
            ActionAuthorizationPolicy.ActionKind.SEND_EMAIL -> payloadKind == "SEND_EMAIL"
            ActionAuthorizationPolicy.ActionKind.CREATE_NOTE -> payloadKind == "CREATE_NOTE"
            ActionAuthorizationPolicy.ActionKind.CREATE_REMINDER -> payloadKind == "CREATE_REMINDER"
            ActionAuthorizationPolicy.ActionKind.CHANGE_SYSTEM_SETTING ->
                payloadKind == "TORCH_ON" || payloadKind == "TORCH_OFF"
            else -> false
        }

    private fun ActionAuthorizationPolicy.Plan.toMap(digest: String) = mapOf(
        "actionId" to actionId,
        "decision" to code.name,
        "explanation" to explanation,
        "risk" to risk.name,
        "route" to route.name,
        "preview" to preview,
        "payloadSha256" to digest,
        "expiresAtElapsedRealtimeMs" to expiresAtEpochMs,
        "requiresDeviceAuthentication" to requiresDeviceAuthentication,
    )

    private fun AndroidActionRouter.Result.toMap(): Map<String, Any?> = when (this) {
        is AndroidActionRouter.Result.Launched -> mapOf("result" to "launched", "action" to action)
        is AndroidActionRouter.Result.NoteCreated -> mapOf("result" to "note_created", "id" to id)
        is AndroidActionRouter.Result.ReminderCreated ->
            mapOf("result" to "reminder_created", "id" to id, "precision" to precision.name)
        is AndroidActionRouter.Result.TorchChanged -> mapOf("result" to "torch_changed", "enabled" to enabled)
        is AndroidActionRouter.Result.Contacts -> mapOf(
            "result" to "contacts",
            "items" to candidates.map {
                mapOf("contactId" to it.contactId, "displayName" to it.displayName, "phoneNumber" to it.phoneNumber)
            }
        )
        is AndroidActionRouter.Result.Rejected -> mapOf("result" to "rejected", "reason" to reason)
    }

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding?.removeRequestPermissionsResultListener(permissionResultListener)
        activityBinding = binding
        binding.addRequestPermissionsResultListener(permissionResultListener)
        activity = binding.activity
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivityForConfigChanges() = detachActivity(clearPendingPermissions = false)
    override fun onDetachedFromActivity() = detachActivity(clearPendingPermissions = true)

    private fun detachActivity(clearPendingPermissions: Boolean) {
        activityBinding?.removeRequestPermissionsResultListener(permissionResultListener)
        activityBinding = null
        activity = null
        if (clearPendingPermissions) {
            synchronized(pendingPermissions) {
                pendingPermissions.values.forEach {
                    it.result.error("ACTIVITY_DETACHED", "Permission request was interrupted", null)
                }
                pendingPermissions.clear()
            }
        }
        synchronized(prepared) {
            prepared.values.forEach {
                it.bytes.fill(0)
                it.plan.permit?.let { permit -> policy.revoke(permit) }
            }
            prepared.clear()
        }
        policy.clearForProcessTeardown()
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        detachActivity(clearPendingPermissions = true)
        channel?.setMethodCallHandler(null)
        channel = null
        appContext = null
        actionExecutor.shutdownNow()
    }

    companion object {
        const val CHANNEL = "com.noryx.mobile/actions"
        private const val MAX_PREPARED = 16
        private const val PERMISSION_PREFS = "noryx_action_permission_requests"
        private const val FIRST_PERMISSION_REQUEST_CODE = 24_600
        private const val LAST_PERMISSION_REQUEST_CODE = 24_699
        private const val MAX_PERMISSION_REQUESTS = 2
        private val SUPPORTED_KINDS = setOf(
            ActionAuthorizationPolicy.ActionKind.OPEN_APP,
            ActionAuthorizationPolicy.ActionKind.DIAL_CONTACT,
            ActionAuthorizationPolicy.ActionKind.SEND_MESSAGE,
            ActionAuthorizationPolicy.ActionKind.SEND_EMAIL,
            ActionAuthorizationPolicy.ActionKind.CREATE_NOTE,
            ActionAuthorizationPolicy.ActionKind.CREATE_REMINDER,
            ActionAuthorizationPolicy.ActionKind.CHANGE_SYSTEM_SETTING,
        )
    }
}

/** The genuine app must wire its single database/runtime/router instance here. */
object NoryxActionBridgeHooks {
    @Volatile var routerFactory: ((Context) -> AndroidActionRouter)? = null
}
