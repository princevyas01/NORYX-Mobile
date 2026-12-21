from __future__ import annotations

import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ANDROID = ROOT / "implementation" / "android" / "src" / "main" / "kotlin" / "com" / "noryx" / "mobile"
ACTIONS = ANDROID / "actions"
POLICY = ACTIONS / "ActionAuthorizationPolicy.kt"
ROUTER = ACTIONS / "AndroidActionRouter.kt"
BRIDGE = ACTIONS / "NoryxActionBridge.kt"
SIGNER = ACTIONS / "BiometricPerUseSigner.kt"
FLUTTER = ROOT / "implementation" / "flutter" / "lib" / "noryx_action_bridge.dart"
GMAIL = ANDROID / "cloud" / "GmailRestClient.kt"


class M016ActionRouterContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.policy = POLICY.read_text(encoding="utf-8")
        cls.router = ROUTER.read_text(encoding="utf-8")
        cls.bridge = BRIDGE.read_text(encoding="utf-8")
        cls.signer = SIGNER.read_text(encoding="utf-8")
        cls.flutter = FLUTTER.read_text(encoding="utf-8")
        cls.gmail = GMAIL.read_text(encoding="utf-8")

    def test_policy_is_in_the_integratable_android_source_tree(self):
        self.assertTrue(POLICY.is_file())
        self.assertIn("package com.noryx.mobile.actions", self.policy)
        self.assertIn("import java.io.IOException", self.policy)

    def test_authorization_policy_is_not_only_a_reference_test_fixture(self):
        self.assertIn("class ActionAuthorizationPolicy", self.policy)
        self.assertIn("ActionAuthorizationPolicy", self.router)
        self.assertIn("ActionAuthorizationPolicy", self.bridge)

    def test_policy_uses_one_use_permits_and_frozen_action_payloads(self):
        self.assertIn("fun consume(", self.policy)
        self.assertIn("permits.remove(token)", self.policy)
        self.assertIn("AuthorizedActionPayload.freeze", self.policy)
        self.assertIn("claimForTransport()", self.policy)
        self.assertIn("check(!claimed)", self.policy)

    def test_sensitive_actions_require_explicit_confirmation(self):
        self.assertIn("ActionKind.SEND_EMAIL", self.policy)
        self.assertIn("ActionKind.SEND_MESSAGE", self.policy)
        self.assertIn("ActionKind.DIAL_CONTACT", self.policy)
        self.assertIn("Risk.CONSEQUENTIAL", self.policy)
        self.assertIn("CONFIRMATION_REQUIRED", self.policy)
        self.assertIn("showDialog<bool>", self.flutter)
        self.assertIn("barrierDismissible: false", self.flutter)

    def test_router_executes_only_consumed_authorized_payload(self):
        consume_at = self.bridge.index("policy.consume(")
        authorized_at = self.bridge.index("consumed.authorizedPayload", consume_at)
        execute_at = self.bridge.index("router.executeOnce(actionPayload)", authorized_at)
        self.assertLess(consume_at, authorized_at)
        self.assertLess(authorized_at, execute_at)
        self.assertNotIn("router.executeOnce(item.bytes)", self.bridge)

    def test_action_kind_is_matched_to_canonical_native_payload(self):
        self.assertIn("kindMatches(kind, nativeKind)", self.bridge)
        self.assertIn("payloadKind == \"SEND_EMAIL\"", self.bridge)
        self.assertIn("payloadKind == \"SEND_MESSAGE\"", self.bridge)
        self.assertIn("payloadKind == \"DIAL_CONTACT\"", self.bridge)

    def test_actions_fail_closed_without_registered_router(self):
        self.assertIn("NoryxActionBridgeHooks.routerFactory", self.bridge)
        self.assertIn("Action router has not been connected by the authentic application", self.bridge)
        self.assertIn("routerFactory", self.bridge)

    def test_direct_call_is_disabled_by_default_and_router_uses_dialer(self):
        self.assertIn("allowDirectCall: Boolean = false", self.policy)
        self.assertIn("Intent.ACTION_DIAL", self.router)
        self.assertNotIn("Intent.ACTION_CALL", self.router)
        self.assertNotIn("Telephony.Sms", self.router)
        self.assertNotIn("SmsManager", self.router)

    def test_sms_is_composed_not_sent_silently(self):
        self.assertIn("Intent.ACTION_SENDTO", self.router)
        self.assertIn('Uri.fromParts("smsto", safe, null)', self.router)
        self.assertIn('"SMS_COMPOSER"', self.router)
        self.assertNotIn("SmsManager", self.router)

    def test_email_fallback_opens_explicit_mail_composer(self):
        self.assertIn("Intent.ACTION_SENDTO", self.router)
        self.assertIn('Uri.parse("mailto:${Uri.encode(address)}")', self.router)
        self.assertIn('"EMAIL_COMPOSER"', self.router)

    def test_gmail_send_is_native_and_never_exposed_as_flutter_method(self):
        self.assertIn("sendAuthorizedDraftAction(json)", self.router)
        self.assertIn("sendAuthorizedDraftAction", self.gmail)
        self.assertNotIn("sendEmail", self.flutter)
        self.assertNotIn("sendAuthorizedDraftAction", self.flutter)

    def test_uncertain_email_send_result_blocks_automatic_retry(self):
        self.assertIn("GmailSendOutcomeUnknownException", self.router)
        self.assertIn("Check the Gmail Sent folder before retrying", self.router)
        self.assertIn("Gmail did not confirm whether the message was sent", self.gmail)

    def test_app_launch_checks_exact_allowlist(self):
        self.assertIn("require(packageName in allowedPackages)", self.router)
        self.assertIn("getLaunchIntentForPackage(packageName)", self.router)
        self.assertIn("require(allowedPackages.all { it.matches(PACKAGE_NAME) })", self.router)

    def test_contact_queries_require_runtime_permission_and_bound_results(self):
        self.assertIn("Manifest.permission.READ_CONTACTS", self.router)
        self.assertIn("checkSelfPermission", self.router)
        self.assertIn("limit in 1..20", self.router)

    def test_flashlight_requires_camera_permission_and_flash_hardware(self):
        self.assertIn("Manifest.permission.CAMERA", self.router)
        self.assertIn("FLASH_INFO_AVAILABLE", self.router)
        self.assertIn("cameraManager.setTorchMode", self.router)

    def test_action_work_runs_off_the_flutter_main_thread(self):
        self.assertIn('Thread(it, "NoryxAndroidActions")', self.bridge)
        self.assertIn("actionExecutor.execute", self.bridge)
        self.assertIn("mainHandler.post", self.bridge)

    def test_pending_action_bytes_are_cleared_on_cancel_and_teardown(self):
        self.assertIn("removed?.bytes?.fill(0)", self.bridge)
        self.assertIn("it.bytes.fill(0)", self.bridge)
        self.assertIn("policy.clearForProcessTeardown()", self.bridge)

    def test_biometric_proof_is_bound_to_exact_action_digest(self):
        self.assertIn("Signature.getInstance(SIGNATURE_ALGORITHM)", self.signer)
        self.assertIn("verifier.update(actionDigestSha256.lowercase()", self.signer)
        self.assertIn("verifier.verify(signatureBytes)", self.signer)
        self.assertIn("setUserAuthenticationRequired(true)", self.signer)

    def test_biometric_key_is_authentication_per_use(self):
        self.assertIn("setUserAuthenticationParameters(", self.signer)
        self.assertIn("0,", self.signer)
        self.assertIn("AUTH_BIOMETRIC_STRONG", self.signer)

    def test_action_execution_rechecks_foreground_visibility(self):
        self.assertIn("visibleActivity()", self.bridge)
        self.assertIn("appVisibleNow = current.hasWindowFocus()", self.bridge)
        self.assertIn("!current.isDestroyed", self.bridge)

    def test_router_never_uses_voice_match_as_authorization(self):
        self.assertNotIn("speaker", self.policy.lower())
        self.assertNotIn("voiceMatch", self.bridge)
        self.assertNotIn("voiceMatch", self.router)

    def test_androidx_biometric_prompt_receives_fragment_activity_not_plain_activity(self):
        self.assertIn("import androidx.fragment.app.FragmentActivity", self.signer)
        self.assertIn("activity: FragmentActivity", self.signer)
        self.assertNotIn("activity: Activity,", self.signer)

    def test_plugin_fails_closed_when_host_is_not_fragment_activity(self):
        self.assertIn("current as? FragmentActivity", self.bridge)
        self.assertIn('"BIOMETRIC_HOST_UNSUPPORTED"', self.bridge)
        self.assertIn("secure device authentication", self.bridge)


if __name__ == "__main__":
    unittest.main()
