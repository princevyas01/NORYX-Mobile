from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
ANDROID = ROOT / "implementation/android/src/main/kotlin/com/noryx/mobile/cloud"
FLUTTER = ROOT / "implementation/flutter/lib"


class GmailOAuthContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.provider = (ANDROID / "GoogleIdentityGmailAuthProvider.kt").read_text()
        cls.bridge = (ANDROID / "NoryxGmailBridge.kt").read_text()
        cls.client = (ANDROID / "GmailRestClient.kt").read_text()
        cls.dart = (FLUTTER / "noryx_gmail_bridge.dart").read_text()
        cls.screen = (FLUTTER / "noryx_gmail_access_screen.dart").read_text()

    def test_uses_google_identity_authorization_client_not_legacy_signin(self):
        self.assertIn("Identity.getAuthorizationClient", self.provider)
        self.assertIn("AuthorizationRequest.builder()", self.provider)
        self.assertNotIn("GoogleSignInClient", self.provider)
        self.assertNotIn("GoogleSignInOptions", self.provider)
        self.assertNotIn("GoogleSignIn.getClient", self.provider)

    def test_exact_minimum_scopes_are_registered(self):
        self.assertIn("gmail.readonly", self.provider)
        self.assertIn("gmail.compose", self.provider)
        self.assertIn("val COMPOSE_SCOPES: Set<String> = setOf(SCOPE_GMAIL_COMPOSE)", self.provider)
        self.assertNotIn("https://mail.google.com/", self.provider)
        self.assertNotIn("gmail.modify", self.provider)
        self.assertIn("private val DRAFT_SCOPES = setOf(SCOPE_GMAIL_COMPOSE)", self.client)

    def test_oauth_result_requires_all_requested_scopes(self):
        self.assertIn("granted.containsAll(requiredScopes)", self.provider)
        self.assertIn('"SCOPE_NOT_GRANTED"', self.provider)

    def test_oauth_tokens_never_enter_flutter_bridge_maps(self):
        self.assertIn("tokenReturnedToFlutter", self.bridge)
        self.assertIn("false", self.bridge)
        self.assertNotIn('"accessToken" to', self.bridge)
        self.assertNotIn("accessToken:", self.dart)

    def test_provider_does_not_persist_tokens_in_noryx_storage(self):
        self.assertNotIn("SharedPreferences", self.provider)
        self.assertNotIn("AndroidSecretVault", self.provider)
        self.assertIn("never persisted by NORYX", self.provider)

    def test_invalid_access_token_is_cleared_after_http_401(self):
        self.assertIn("invalidateAccessToken(token)", self.client)
        self.assertIn("if (code == 401)", self.client)
        self.assertIn("clearToken(", self.provider)

    def test_disconnect_revokes_google_authorization(self):
        self.assertIn("revokeAccess(RevokeAccessRequest.builder().build())", self.provider)
        self.assertIn('"disconnect" -> {\n                if (!requireVisibleActivity(result)) return\n                disconnect(result, provider)', self.bridge)

    def test_flutter_bridge_has_no_direct_send_method(self):
        self.assertNotIn("sendEmail", self.dart)
        self.assertNotIn("sendAuthorizedDraftAction", self.dart)
        self.assertIn("createDraft", self.dart)

    def test_native_send_route_is_documented_as_m016_only(self):
        self.assertIn("must enter through the M016 one-use action authorization", self.bridge)
        self.assertIn("sendAuthorizedDraftAction", self.client)

    def test_gmail_access_screen_discloses_restricted_scopes(self):
        self.assertIn("gmail.readonly", self.screen)
        self.assertIn("gmail.compose", self.screen)
        self.assertIn("also permits send", self.screen)
        self.assertIn("restricted", self.screen.lower())

    def test_android_activity_result_is_required_for_interactive_consent(self):
        self.assertIn("addActivityResultListener", self.bridge)
        self.assertIn("startIntentSenderForResult", self.bridge)
        self.assertIn("getAuthorizationResultFromIntent", self.provider)

    def test_authorization_token_work_is_off_main_thread(self):
        self.assertIn("Looper.myLooper() != Looper.getMainLooper()", self.provider)
        self.assertIn("executor.execute", self.bridge)

    def test_gmail_data_operations_require_a_visible_activity(self):
        self.assertIn('"searchMessages" -> {\n                if (!requireVisibleActivity(result)) return', self.bridge)
        self.assertIn('"getMessage" -> {\n                if (!requireVisibleActivity(result)) return', self.bridge)
        self.assertIn('"createDraft" -> {\n                if (!requireVisibleActivity(result)) return', self.bridge)
        self.assertIn('"disconnect" -> {\n                if (!requireVisibleActivity(result)) return', self.bridge)

    def test_status_does_not_claim_google_sdk_cache_as_noryx_token_storage(self):
        self.assertIn('"oauthProviderImplementationPresent" to true', self.bridge)
        self.assertIn('"oauthClientConfigurationVerified" to false', self.bridge)
        self.assertIn('"tokenStorage" to "noryx_process_memory_per_request"', self.bridge)
        self.assertNotIn('"oauthProviderConfigured" to true', self.bridge)
        self.assertNotIn("google_play_services_short_lived_cache", self.bridge)

    def test_disconnect_remains_available_after_process_restart(self):
        self.assertIn('onPressed: _busy ? null : _disconnect', self.screen)

    def test_http_connection_is_disconnected_even_if_request_body_write_fails(self):
        connection = self.client.index("val connection = URL(url).openConnection()")
        disconnect = self.client.index("connection.disconnect()", connection)
        finally_block = self.client.rfind("} finally {", connection, disconnect)
        self.assertGreater(finally_block, connection)

    def test_ambiguous_gmail_send_outcome_warns_before_retry(self):
        self.assertIn("GmailSendOutcomeUnknownException", self.client)
        self.assertIn("Check Sent before retrying", self.client)
        self.assertIn("Check the Gmail Sent folder before retrying", (ANDROID.parent / "actions" / "AndroidActionRouter.kt").read_text())
        self.assertIn("postJson(\"$BASE/users/me/drafts/send\", body, DRAFT_SCOPES)", self.client)


if __name__ == "__main__":
    unittest.main()
