package com.noryx.mobile.cloud

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Looper
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.AuthorizationResult
import com.google.android.gms.auth.api.identity.ClearTokenRequest
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.auth.api.identity.RevokeAccessRequest
import com.google.android.gms.common.api.Scope
import com.google.android.gms.tasks.Tasks
import java.util.concurrent.TimeUnit

/**
 * Google Identity Services AuthorizationClient adapter for Gmail.
 *
 * Access tokens are never returned to Flutter and are never persisted by NORYX.
 * This class obtains a token on the caller's worker thread only after the user
 * has granted the exact Gmail scopes needed for the requested operation.
 *
 * UI consent is always initiated through authorizeForUi() from a visible
 * Activity. The synchronous GmailRestClient token provider deliberately fails
 * closed if additional consent is required.
 */
class GoogleIdentityGmailAuthProvider(
    context: Context,
) : GmailRestClient.GmailAccessTokenProvider {

    private val applicationContext = context.applicationContext
    private val authClient get() = Identity.getAuthorizationClient(applicationContext)

    data class UiAuthorization(
        val result: AuthorizationResult,
        val requiredScopes: Set<String>,
    )

    fun authorizeForUi(
        activity: Activity,
        requiredScopes: Set<String>,
        onResult: (UiAuthorization) -> Unit,
        onFailure: (Exception) -> Unit,
    ) {
        require(requiredScopes.isNotEmpty())
        val request = requestFor(requiredScopes)
        Identity.getAuthorizationClient(activity)
            .authorize(request)
            .addOnSuccessListener { authorization ->
                onResult(UiAuthorization(authorization, requiredScopes))
            }
            .addOnFailureListener { failure ->
                onFailure(failure)
            }
    }

    fun parseAuthorizationResult(intent: Intent): AuthorizationResult =
        Identity.getAuthorizationClient(applicationContext)
            .getAuthorizationResultFromIntent(intent)

    fun validateAuthorization(
        authorization: AuthorizationResult,
        requiredScopes: Set<String>,
    ): Set<String> {
        if (authorization.hasResolution()) {
            throw GmailAuthorizationException(
                "AUTHORIZATION_PENDING",
                "Google still requires a user consent step",
            )
        }
        val token = authorization.accessToken.orEmpty()
        if (token.isBlank()) {
            throw GmailAuthorizationException(
                "ACCESS_TOKEN_MISSING",
                "Google returned no access token",
            )
        }
        val granted = authorization.grantedScopes.toSet()
        if (!granted.containsAll(requiredScopes)) {
            throw GmailAuthorizationException(
                "SCOPE_NOT_GRANTED",
                "The requested Gmail permissions were not all granted",
            )
        }
        return granted
    }

    override fun accessToken(requiredScopes: Set<String>): String {
        check(Looper.myLooper() != Looper.getMainLooper()) {
            "Gmail authorization token retrieval must run off the main thread"
        }
        require(requiredScopes.isNotEmpty())
        val authorization = try {
            Tasks.await(
                authClient.authorize(requestFor(requiredScopes)),
                TOKEN_REQUEST_TIMEOUT_SECONDS,
                TimeUnit.SECONDS,
            )
        } catch (failure: Exception) {
            throw GmailAuthorizationException(
                "AUTHORIZATION_UNAVAILABLE",
                "Google authorization could not be completed",
                failure,
            )
        }
        validateAuthorization(authorization, requiredScopes)
        return requireNotNull(authorization.accessToken) { "Google returned no access token" }
    }

    override fun invalidateAccessToken(token: String) {
        check(Looper.myLooper() != Looper.getMainLooper()) {
            "Google token invalidation must run off the main thread"
        }
        require(token.isNotBlank() && token.length <= 8_192)
        try {
            Tasks.await(
                authClient.clearToken(
                    ClearTokenRequest.builder().setToken(token).build()
                ),
                TOKEN_REQUEST_TIMEOUT_SECONDS,
                TimeUnit.SECONDS,
            )
        } catch (failure: Exception) {
            throw GmailAuthorizationException(
                "TOKEN_CACHE_CLEAR_FAILED",
                "Google's cached access token could not be cleared",
                failure,
            )
        }
    }

    fun revokeAllAccess() {
        check(Looper.myLooper() != Looper.getMainLooper()) {
            "Google access revocation must run off the main thread"
        }
        try {
            Tasks.await(
                authClient.revokeAccess(RevokeAccessRequest.builder().build()),
                TOKEN_REQUEST_TIMEOUT_SECONDS,
                TimeUnit.SECONDS,
            )
        } catch (failure: Exception) {
            throw GmailAuthorizationException(
                "REVOCATION_FAILED",
                "Google did not confirm Gmail access revocation",
                failure,
            )
        }
    }

    private fun requestFor(scopes: Set<String>): AuthorizationRequest =
        AuthorizationRequest.builder()
            .setRequestedScopes(scopes.sorted().map(::Scope))
            .build()

    class GmailAuthorizationException(
        val code: String,
        message: String,
        cause: Throwable? = null,
    ) : Exception(message, cause)

    companion object {
        const val SCOPE_GMAIL_READONLY =
            "https://www.googleapis.com/auth/gmail.readonly"
        const val SCOPE_GMAIL_COMPOSE =
            "https://www.googleapis.com/auth/gmail.compose"

        val READ_SCOPES: Set<String> = setOf(SCOPE_GMAIL_READONLY)
        val COMPOSE_SCOPES: Set<String> = setOf(SCOPE_GMAIL_COMPOSE)

        private const val TOKEN_REQUEST_TIMEOUT_SECONDS = 30L
    }
}
