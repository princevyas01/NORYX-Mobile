package com.noryx.mobile.cloud

import android.app.Activity
import android.content.Context
import android.os.SystemClock
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Flutter bridge for explicit per-request Gemini consent. Cloud access is
 * disabled by default. The bridge keeps consent receipts and exact payload
 * bytes only in memory and clears them when the Activity detaches.
 */
class NoryxGeminiBridge : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {
    private data class PendingCloudTask(
        val request: GeminiConsentGate.Request,
        val payload: ByteArray,
    )

    private var appContext: Context? = null
    @Volatile private var activity: Activity? = null
    private var channel: MethodChannel? = null
    private val executor = Executors.newSingleThreadExecutor { Thread(it, "NoryxGeminiHttp").apply { isDaemon = true } }
    private val gate = GeminiConsentGate(clock = { SystemClock.elapsedRealtime() })
    private val pending = linkedMapOf<String, PendingCloudTask>()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val context = appContext ?: return result.error("DETACHED", "Gemini bridge detached", null)
        when (call.method) {
            "settings" -> {
                val vault = AndroidSecretVault(context)
                result.success(
                    mapOf(
                        "cloudEnabled" to cloudEnabled(context),
                        "apiKeyConfigured" to (vault.get(API_KEY_NAME)?.let { key ->
                            key.fill('\u0000')
                            true
                        } ?: false),
                    )
                )
            }
            "setCloudEnabled" -> {
                val enabled = call.argument<Boolean>("enabled")
                    ?: return result.error("INVALID_ARGUMENT", "enabled is required", null)
                context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                    .putBoolean(CLOUD_ENABLED, enabled).apply()
                if (!enabled) clearPending()
                result.success(enabled)
            }
            "saveApiKey" -> {
                val key = call.argument<String>("apiKey")
                    ?: return result.error("INVALID_ARGUMENT", "apiKey is required", null)
                try {
                    AndroidSecretVault(context).put(API_KEY_NAME, key.toCharArray())
                    result.success(true)
                } catch (failure: Exception) {
                    result.error("API_KEY_REJECTED", failure.message, null)
                }
            }
            "deleteApiKey" -> result.success(AndroidSecretVault(context).delete(API_KEY_NAME))
            "prepareCloudRequest" -> prepare(context, call, result)
            "approveAndSend" -> send(context, call, result)
            else -> result.notImplemented()
        }
    }

    private fun prepare(context: Context, call: MethodCall, result: MethodChannel.Result) {
        val current = activity
        if (current == null || current.isFinishing || !current.hasWindowFocus()) {
            result.error("NOT_VISIBLE", "Cloud requests must be prepared from a visible NORYX screen", null)
            return
        }
        if (!cloudEnabled(context)) {
            result.error("CLOUD_DISABLED", "Enable cloud processing in settings before requesting Gemini", null)
            return
        }
        val payloadText = call.argument<String>("payloadJson")
            ?: return result.error("INVALID_PAYLOAD", "payloadJson is required", null)
        val payload = payloadText.toByteArray(Charsets.UTF_8)
        if (payload.isEmpty() || payload.size > GeminiConsentGate.MAX_PAYLOAD_BYTES) {
            result.error("PAYLOAD_SIZE", "Cloud payload exceeds the configured size limit", null)
            return
        }

        try {
            val categories = (call.argument<List<String>>("dataCategories") ?: emptyList())
                .map { GeminiConsentGate.DataCategory.valueOf(it) }.toSet()
            val taskType = GeminiConsentGate.TaskType.valueOf(
                call.argument<String>("taskType") ?: "OTHER"
            )
            val modelId = call.argument<String>("modelId") ?: error("modelId is required")
            val requestId = UUID.randomUUID().toString()
            val request = GeminiConsentGate.Request(
                requestId = requestId,
                taskType = taskType,
                modelId = modelId,
                reasonLocalIsInsufficient = call.argument<String>("reasonLocalIsInsufficient") ?: error("reasonLocalIsInsufficient is required"),
                contentDisclosure = call.argument<String>("contentDisclosure") ?: error("contentDisclosure is required"),
                dataCategories = categories,
                includesPersonalData = call.argument<Boolean>("includesPersonalData") ?: false,
                payloadSha256 = GeminiConsentGate.sha256Of(payload),
                payloadSizeBytes = payload.size,
                createdAtEpochMs = SystemClock.elapsedRealtime(),
                appVisible = true,
                userInitiated = call.argument<Boolean>("userInitiated") ?: false,
                cloudEnabled = cloudEnabled(context),
                localCapabilityInsufficient = call.argument<Boolean>("localCapabilityInsufficient") ?: false,
                explicitlyRequestedGemini = call.argument<Boolean>("explicitlyRequestedGemini") ?: false,
            )
            val decision = gate.prepare(request)
            val prompt = decision.prompt
                ?: return result.success(mapOf("decision" to decision.code.name, "explanation" to decision.explanation))
            synchronized(pending) {
                if (pending.size >= MAX_PENDING) error("Too many pending consent requests")
                pending[requestId] = PendingCloudTask(request, payload.copyOf())
            }
            payload.fill(0)
            result.success(
                mapOf(
                    "decision" to decision.code.name,
                    "requestId" to prompt.requestId,
                    "taskType" to prompt.taskType.name,
                    "modelId" to prompt.modelId,
                    "reason" to prompt.reason,
                    "contentDisclosure" to prompt.contentDisclosure,
                    "dataCategories" to prompt.dataCategories.map { it.name },
                    "includesPersonalData" to prompt.includesPersonalData,
                    "payloadSha256Prefix" to prompt.payloadSha256Prefix,
                    "payloadSha256" to request.payloadSha256,
                    "payloadSizeBytes" to prompt.payloadSizeBytes,
                    "expiresAtElapsedRealtimeMs" to prompt.expiresAtEpochMs,
                )
            )
        } catch (failure: Exception) {
            payload.fill(0)
            result.error("CONSENT_PREPARATION_FAILED", failure.message, null)
        }
    }

    private fun send(context: Context, call: MethodCall, result: MethodChannel.Result) {
        val current = activity
        if (current == null || current.isFinishing || !current.hasWindowFocus()) {
            result.error("NOT_VISIBLE", "Cloud approval and transmission require a visible NORYX screen", null)
            return
        }
        val requestId = call.argument<String>("requestId")
            ?: return result.error("INVALID_REQUEST", "requestId is required", null)
        val task = synchronized(pending) { pending.remove(requestId) }
            ?: return result.error("NOT_PENDING", "Cloud consent request is missing or already consumed", null)
        val confirmed = call.argument<Boolean>("confirmed") ?: false
        val displayedDigest = call.argument<String>("displayedPayloadSha256")
            ?: task.request.payloadSha256
        val approval = gate.approve(
            requestId = requestId,
            displayedPayloadSha256 = displayedDigest,
            userConfirmed = confirmed,
            appVisibleNow = current.hasWindowFocus() && !current.isFinishing,
        )
        val receipt = approval.receipt
        if (approval.code != GeminiConsentGate.DecisionCode.APPROVAL_ISSUED || receipt == null) {
            task.payload.fill(0)
            result.success(mapOf("decision" to approval.code.name, "explanation" to approval.explanation))
            return
        }

        executor.execute {
            try {
                val client = GeminiRestClient(
                    gate = gate,
                    vault = AndroidSecretVault(context),
                    cloudEnabledNow = { cloudEnabled(context) },
                    appVisibleNow = {
                        val visible = activity
                        visible != null && !visible.isFinishing && visible.hasWindowFocus()
                    },
                )
                val response = client.generateContent(task.request, receipt, task.payload)
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    result.success(
                        mapOf(
                            "decision" to "SENT",
                            "model" to response.model,
                            "httpStatus" to response.httpStatus,
                            "text" to response.text,
                        )
                    )
                }
            } catch (failure: Exception) {
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    result.error("GEMINI_REQUEST_FAILED", failure.message ?: "Gemini request failed", null)
                }
            } finally {
                task.payload.fill(0)
            }
        }
    }

    private fun cloudEnabled(context: Context): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(CLOUD_ENABLED, false)

    private fun clearPending() {
        synchronized(pending) {
            pending.values.forEach { it.payload.fill(0) }
            pending.clear()
        }
        gate.clearForProcessTeardown()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
        clearPending()
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        activity = null
        clearPending()
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        clearPending()
        channel?.setMethodCallHandler(null)
        channel = null
        appContext = null
        executor.shutdownNow()
    }

    companion object {
        private const val CHANNEL = "com.noryx.mobile/gemini"
        private const val PREFS = "noryx_cloud_settings"
        private const val CLOUD_ENABLED = "cloud_enabled"
        private const val API_KEY_NAME = "gemini_api_key"
        private const val MAX_PENDING = 8
    }
}
