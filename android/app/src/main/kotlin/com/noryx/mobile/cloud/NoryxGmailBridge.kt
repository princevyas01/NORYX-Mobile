package com.noryx.mobile.cloud

import android.app.Activity
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.IntentSender
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.util.concurrent.Executors

/**
 * Gmail bridge with Google Identity AuthorizationClient.
 *
 * OAuth tokens never cross the Flutter channel and are not stored by NORYX.
 * The app must register this plugin only after confirming the real package
 * signature/client configuration. Message sending has deliberately no direct
 * method here: it must enter through the M016 one-use action authorization.
 */
class NoryxGmailBridge : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {
    private data class PendingAuthorization(
        val scopes: Set<String>,
        val accessLevel: String,
        val result: MethodChannel.Result,
    )

    private var appContext: Context? = null
    @Volatile private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var channel: MethodChannel? = null
    private var authProvider: GoogleIdentityGmailAuthProvider? = null
    private var pendingAuthorization: PendingAuthorization? = null
    private val executor = Executors.newSingleThreadExecutor {
        Thread(it, "NoryxGmailApi").apply { isDaemon = true }
    }
    private val main = Handler(Looper.getMainLooper())

    private val activityResultListener = PluginRegistry.ActivityResultListener {
            requestCode, resultCode, data ->
        handleActivityResult(requestCode, resultCode, data)
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        authProvider = GoogleIdentityGmailAuthProvider(binding.applicationContext)
        NoryxGmailAuthRegistry.provider = authProvider
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val provider = authProvider
        if (provider == null) {
            result.error("GMAIL_OAUTH_UNAVAILABLE", "Google authorization provider is unavailable", null)
            return
        }

        when (call.method) {
            "status" -> {
                result.success(
                    mapOf(
                        "oauthProviderImplementationPresent" to true,
                        "oauthClientConfigurationVerified" to false,
                        "tokenStorage" to "noryx_process_memory_per_request",
                        "noryxPersistsAccessTokens" to false,
                        "sendMethodExposedToFlutter" to false,
                    )
                )
            }
            "connect" -> connect(call, result, provider)
            "disconnect" -> {
                if (!requireVisibleActivity(result)) return
                disconnect(result, provider)
            }
            "searchMessages" -> {
                if (!requireVisibleActivity(result)) return
                val query = call.argument<String>("query")
                    ?: return result.error("INVALID_QUERY", "query is required", null)
                val max = call.argument<Int>("maxResults") ?: 25
                executor.execute {
                    try {
                        val summaries = GmailRestClient(provider).searchMessages(query, max).map {
                            mapOf("id" to it.id, "threadId" to it.threadId, "snippet" to it.snippet)
                        }
                        main.post { result.success(summaries) }
                    } catch (failure: Exception) {
                        main.post {
                            result.error("GMAIL_SEARCH_FAILED", safeMessage(failure), null)
                        }
                    }
                }
            }
            "getMessage" -> {
                if (!requireVisibleActivity(result)) return
                val id = call.argument<String>("messageId")
                    ?: return result.error("INVALID_ID", "messageId is required", null)
                executor.execute {
                    try {
                        val message = GmailRestClient(provider).getMessage(id)
                        main.post {
                            result.success(
                                mapOf(
                                    "id" to message.id,
                                    "threadId" to message.threadId,
                                    "from" to message.from,
                                    "to" to message.to,
                                    "subject" to message.subject,
                                    "date" to message.date,
                                    "plainTextBody" to message.plainTextBody,
                                    "labels" to message.labels,
                                )
                            )
                        }
                    } catch (failure: Exception) {
                        main.post {
                            result.error("GMAIL_READ_FAILED", safeMessage(failure), null)
                        }
                    }
                }
            }
            "createDraft" -> {
                if (!requireVisibleActivity(result)) return
                val to = call.argument<String>("to")
                    ?: return result.error("INVALID_DRAFT", "to is required", null)
                val subject = call.argument<String>("subject") ?: ""
                val body = call.argument<String>("body") ?: ""
                executor.execute {
                    try {
                        val draft = GmailRestClient(provider).createDraft(to, subject, body)
                        main.post {
                            result.success(
                                mapOf("draftId" to draft.draftId, "messageId" to draft.messageId)
                            )
                        }
                    } catch (failure: Exception) {
                        main.post {
                            result.error("GMAIL_DRAFT_FAILED", safeMessage(failure), null)
                        }
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun connect(
        call: MethodCall,
        result: MethodChannel.Result,
        provider: GoogleIdentityGmailAuthProvider,
    ) {
        val current = visibleActivity()
            ?: return result.error("NOT_VISIBLE", "Gmail permissions must be requested from a visible NORYX screen", null)
        val accessLevel = call.argument<String>("accessLevel") ?: "read"
        val scopes = when (accessLevel) {
            "read" -> GoogleIdentityGmailAuthProvider.READ_SCOPES
            "compose" -> GoogleIdentityGmailAuthProvider.COMPOSE_SCOPES
            else -> return result.error("INVALID_ACCESS_LEVEL", "accessLevel must be read or compose", null)
        }
        synchronized(this) {
            if (pendingAuthorization != null) {
                return result.error("AUTHORIZATION_BUSY", "A Gmail authorization flow is already active", null)
            }
        }

        provider.authorizeForUi(
            activity = current,
            requiredScopes = scopes,
            onResult = { authorization ->
                main.post {
                    try {
                        if (!authorization.result.hasResolution()) {
                            val granted = provider.validateAuthorization(
                                authorization.result,
                                authorization.requiredScopes,
                            )
                            result.success(
                                mapOf(
                                    "authorized" to true,
                                    "accessLevel" to accessLevel,
                                    "grantedScopes" to granted.intersect(scopes).sorted(),
                                    "tokenReturnedToFlutter" to false,
                                )
                            )
                        } else {
                            val pendingIntent = authorization.result.pendingIntent
                                ?: throw IllegalStateException("Google authorization returned no consent intent")
                            synchronized(this) {
                                pendingAuthorization = PendingAuthorization(scopes, accessLevel, result)
                            }
                            launchAuthorization(current, pendingIntent)
                        }
                    } catch (failure: Exception) {
                        synchronized(this) { pendingAuthorization = null }
                        result.error("GMAIL_AUTHORIZATION_FAILED", safeMessage(failure), null)
                    }
                }
            },
            onFailure = { failure ->
                main.post {
                    result.error("GMAIL_AUTHORIZATION_FAILED", safeMessage(failure), null)
                }
            },
        )
    }

    private fun launchAuthorization(activity: Activity, pendingIntent: PendingIntent) {
        try {
            activity.startIntentSenderForResult(
                pendingIntent.intentSender,
                AUTHORIZATION_REQUEST_CODE,
                null,
                0,
                0,
                0,
            )
        } catch (failure: IntentSender.SendIntentException) {
            val pending = synchronized(this) {
                pendingAuthorization.also { pendingAuthorization = null }
            }
            pending?.result?.error(
                "GMAIL_CONSENT_LAUNCH_FAILED",
                "Google's permission screen could not be opened",
                null,
            )
        }
    }

    private fun handleActivityResult(
        requestCode: Int,
        resultCode: Int,
        data: Intent?,
    ): Boolean {
        if (requestCode != AUTHORIZATION_REQUEST_CODE) return false
        val pending = synchronized(this) {
            pendingAuthorization.also { pendingAuthorization = null }
        } ?: return true

        if (resultCode != Activity.RESULT_OK || data == null) {
            pending.result.error("GMAIL_CONSENT_CANCELLED", "Gmail access was not granted", null)
            return true
        }

        try {
            val provider = authProvider
                ?: throw IllegalStateException("Gmail authorization provider detached")
            val authorization = provider.parseAuthorizationResult(data)
            val granted = provider.validateAuthorization(authorization, pending.scopes)
            pending.result.success(
                mapOf(
                    "authorized" to true,
                    "accessLevel" to pending.accessLevel,
                    "grantedScopes" to granted.intersect(pending.scopes).sorted(),
                    "tokenReturnedToFlutter" to false,
                )
            )
        } catch (failure: Exception) {
            pending.result.error("GMAIL_AUTHORIZATION_FAILED", safeMessage(failure), null)
        }
        return true
    }

    private fun disconnect(
        result: MethodChannel.Result,
        provider: GoogleIdentityGmailAuthProvider,
    ) {
        executor.execute {
            try {
                provider.revokeAllAccess()
                main.post {
                    result.success(
                        mapOf(
                            "revoked" to true,
                            "message" to "Google authorization was revoked",
                        )
                    )
                }
            } catch (failure: Exception) {
                main.post {
                    result.error("GMAIL_REVOCATION_FAILED", safeMessage(failure), null)
                }
            }
        }
    }

    private fun requireVisibleActivity(result: MethodChannel.Result): Boolean {
        if (visibleActivity() != null) return true
        result.error(
            "NOT_VISIBLE",
            "Gmail access requires an explicit action from a visible NORYX screen",
            null,
        )
        return false
    }

    private fun visibleActivity(): Activity? {
        val current = activity ?: return null
        return current.takeIf { !it.isFinishing && !it.isDestroyed && it.hasWindowFocus() }
    }

    private fun attachActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        activity = binding.activity
        binding.addActivityResultListener(activityResultListener)
    }

    private fun detachActivity(binding: ActivityPluginBinding?, interrupted: Boolean) {
        binding?.removeActivityResultListener(activityResultListener)
        activityBinding = null
        activity = null
        if (interrupted) {
            val pending = synchronized(this) {
                pendingAuthorization.also { pendingAuthorization = null }
            }
            pending?.result?.error(
                "GMAIL_AUTH_FLOW_INTERRUPTED",
                "The screen changed during Google authorization. Start the permission flow again.",
                null,
            )
        }
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        attachActivity(binding)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        detachActivity(activityBinding, interrupted = true)
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        attachActivity(binding)
    }

    override fun onDetachedFromActivity() {
        detachActivity(activityBinding, interrupted = true)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        detachActivity(activityBinding, interrupted = true)
        channel?.setMethodCallHandler(null)
        channel = null
        appContext = null
        authProvider?.let {
            if (NoryxGmailAuthRegistry.provider === it) {
                NoryxGmailAuthRegistry.provider = null
            }
        }
        authProvider = null
        executor.shutdownNow()
    }

    private fun safeMessage(failure: Exception): String =
        when (failure) {
            is GoogleIdentityGmailAuthProvider.GmailAuthorizationException ->
                "${failure.code}: ${failure.message}"
            is GmailRestClient.GmailApiException ->
                "Gmail API request failed (HTTP ${failure.status})"
            else -> failure.message?.take(240) ?: "Gmail operation failed"
        }

    companion object {
        private const val CHANNEL = "com.noryx.mobile/gmail"
        private const val AUTHORIZATION_REQUEST_CODE = 0x4E59
    }
}

/** Registry retained for the M016 send-action integration. */
object NoryxGmailAuthRegistry {
    @Volatile
    var provider: GmailRestClient.GmailAccessTokenProvider? = null
}
