from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
NATIVE = ROOT / "implementation/android/src/main/kotlin/com/noryx/mobile/actions/NoryxActionBridge.kt"
ROUTER = ROOT / "implementation/android/src/main/kotlin/com/noryx/mobile/actions/AndroidActionRouter.kt"
DART = ROOT / "implementation/flutter/lib/noryx_action_bridge.dart"
DOC = ROOT / "docs/M016_RUNTIME_PERMISSION_REQUESTS.md"


class M016RuntimePermissionContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.native = NATIVE.read_text(encoding="utf-8")
        cls.router = ROUTER.read_text(encoding="utf-8")
        cls.dart = DART.read_text(encoding="utf-8")
        cls.doc = DOC.read_text(encoding="utf-8")

    def test_permission_channel_method_is_registered(self):
        self.assertIn('"requestActionPermission" -> requestActionPermission(call, result)', self.native)

    def test_settings_channel_method_is_registered(self):
        self.assertIn('"openPermissionSettings" -> openPermissionSettings(result)', self.native)

    def test_native_permission_allowlist_contains_contacts_and_torch_only(self):
        self.assertIn('"contacts" -> Manifest.permission.READ_CONTACTS', self.native)
        self.assertIn('"torch" -> Manifest.permission.CAMERA', self.native)
        self.assertIn('else -> return result.error("UNSUPPORTED_PERMISSION_FEATURE"', self.native)

    def test_no_arbitrary_permission_string_is_accepted_from_flutter(self):
        self.assertNotIn('call.argument<String>("permission")', self.native)
        self.assertNotIn('call.argument<List<String>>("permissions")', self.native)

    def test_permission_request_requires_visible_activity(self):
        body = self.native.split("private fun requestActionPermission", 1)[1].split("private fun handlePermissionResult", 1)[0]
        self.assertIn("visibleActivity()", body)
        self.assertIn("Permission requests require a visible NORYX screen", body)

    def test_already_granted_permission_short_circuits(self):
        body = self.native.split("private fun requestActionPermission", 1)[1].split("private fun handlePermissionResult", 1)[0]
        self.assertIn("ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED", body)
        self.assertIn('"status" to "granted"', body)

    def test_manifest_declaration_is_checked_before_request(self):
        body = self.native.split("private fun requestActionPermission", 1)[1].split("private fun handlePermissionResult", 1)[0]
        self.assertIn("PackageManager.GET_PERMISSIONS", body)
        self.assertIn('"status" to "manifest_missing"', body)

    def test_rationale_requires_explicit_acknowledgement(self):
        body = self.native.split("private fun requestActionPermission", 1)[1].split("private fun handlePermissionResult", 1)[0]
        self.assertIn("ActivityCompat.shouldShowRequestPermissionRationale", body)
        self.assertIn("rationaleAcknowledged", body)
        self.assertIn('"status" to "needs_rationale"', body)

    def test_previously_denied_permission_can_be_routed_to_settings(self):
        body = self.native.split("private fun requestActionPermission", 1)[1].split("private fun handlePermissionResult", 1)[0]
        self.assertIn('getInt("request_count:$feature", 0)', body)
        self.assertIn("requestCount >= MAX_PERMISSION_REQUESTS", body)
        self.assertIn("MAX_PERMISSION_REQUESTS = 2", self.native)
        self.assertIn('"status" to "settings_required"', body)

    def test_first_request_denial_is_not_assumed_permanent(self):
        body = self.native.split("private fun handlePermissionResult", 1)[1].split("private fun openPermissionSettings", 1)[0]
        self.assertIn("requestCount < MAX_PERMISSION_REQUESTS", body)
        self.assertIn("MAX_PERMISSION_REQUESTS = 2", self.native)

    def test_successful_grant_resets_request_counter(self):
        self.assertIn('remove("request_count:$feature")', self.native)
        self.assertIn('remove("request_count:${pending.feature}")', self.native)

    def test_two_request_limit_is_checked_before_rationale_retry(self):
        body = self.native.split("private fun requestActionPermission", 1)[1].split("private fun handlePermissionResult", 1)[0]
        self.assertLess(body.index("requestCount >= MAX_PERMISSION_REQUESTS"), body.index("showRationale && !rationaleAcknowledged"))

    def test_permission_request_uses_activity_compat(self):
        self.assertIn("ActivityCompat.requestPermissions(current, arrayOf(permission), requestCode)", self.native)

    def test_activity_binding_registers_permission_listener(self):
        self.assertIn("binding.addRequestPermissionsResultListener(permissionResultListener)", self.native)
        self.assertIn("activityBinding?.removeRequestPermissionsResultListener(permissionResultListener)", self.native)

    def test_permission_result_checks_exact_permission_and_result_count(self):
        body = self.native.split("private fun handlePermissionResult", 1)[1].split("private fun openPermissionSettings", 1)[0]
        self.assertIn("permissions.size == 1", body)
        self.assertIn("permissions[0] == pending.permission", body)
        self.assertIn("grantResults.size == 1", body)

    def test_configuration_detach_preserves_pending_permission_result(self):
        self.assertIn("onDetachedFromActivityForConfigChanges() = detachActivity(clearPendingPermissions = false)", self.native)

    def test_final_activity_detach_cleans_pending_permissions(self):
        self.assertIn("onDetachedFromActivity() = detachActivity(clearPendingPermissions = true)", self.native)
        self.assertIn('it.result.error("ACTIVITY_DETACHED"', self.native)

    def test_settings_opens_only_app_details_page(self):
        body = self.native.split("private fun openPermissionSettings", 1)[1].split("private fun searchContacts", 1)[0]
        self.assertIn("Settings.ACTION_APPLICATION_DETAILS_SETTINGS", body)
        self.assertIn("Uri.fromParts(\"package\"", body)

    def test_dart_exposes_only_allowlisted_feature_tokens(self):
        body = self.dart.split("Future<NoryxActionPermissionResult> requestPermissionFor", 1)[1].split("Future<void> openPermissionSettings", 1)[0]
        self.assertIn("feature != 'contacts' && feature != 'torch'", body)

    def test_dart_rationale_flag_defaults_to_false(self):
        self.assertIn("bool rationaleAcknowledged = false", self.dart)
        self.assertIn("'rationaleAcknowledged': rationaleAcknowledged", self.dart)

    def test_contact_query_still_checks_permission_at_use_time(self):
        self.assertIn("ContextCompat.checkSelfPermission(app, Manifest.permission.READ_CONTACTS)", self.router)

    def test_torch_action_still_checks_camera_permission_at_use_time(self):
        self.assertIn("ContextCompat.checkSelfPermission(app, Manifest.permission.CAMERA)", self.router)

    def test_no_direct_call_or_sms_permission_added(self):
        for forbidden in ("Manifest.permission.CALL_PHONE", "Manifest.permission.SEND_SMS"):
            self.assertNotIn(forbidden, self.native)
            self.assertNotIn(forbidden, self.router)

    def test_documentation_records_permission_limitations(self):
        self.assertIn("detached source", self.doc.lower())
        self.assertIn("Realme", self.doc)
        self.assertIn("settings_required", self.doc)


if __name__ == "__main__":
    unittest.main()
