from __future__ import annotations

import hashlib
import io
import json
import stat
import tempfile
import unittest
import zipfile
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

from tools.noryx_release_gate import REQUIRED_CHECKS, audit, main


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


class ReleaseGateTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.manifest_path = self.root / "release-manifest.json"
        self.manifest = self._create_valid_manifest()

    def tearDown(self) -> None:
        self.temp.cleanup()

    def _write_zip(self, path: Path, entries: dict[str, bytes]) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for name, payload in entries.items():
                archive.writestr(name, payload)

    def _create_valid_manifest(self) -> dict:
        root = "noryx_mobile"
        self._write_zip(self.root / "artifacts/source.zip", {
            f"{root}/pubspec.yaml": b"name: noryx_mobile\n",
            f"{root}/pubspec.lock": b"packages: {}\n",
            f"{root}/lib/main.dart": b"void main() {}\n",
            f"{root}/android/app/src/main/AndroidManifest.xml": b'<manifest package="com.noryx.mobile"/>',
            f"{root}/android/app/build.gradle.kts": b'android { defaultConfig { applicationId = "com.noryx.mobile" } }\n',
        })
        self._write_zip(self.root / "artifacts/debug.apk", {"classes.dex": b"debug placeholder"})
        self._write_zip(self.root / "artifacts/release.apk", {"classes.dex": b"release placeholder"})
        (self.root / "artifacts/models.json").write_text('{"schema_version":1,"models":[]}', encoding="utf-8")
        (self.root / "artifacts/NOTICES.md").write_text("Licenses", encoding="utf-8")
        (self.root / "artifacts/RELEASE_NOTES.md").write_text("Release notes", encoding="utf-8")
        artifact_paths = {
            "flutter_source_zip": "artifacts/source.zip",
            "debug_apk": "artifacts/debug.apk",
            "release_apk": "artifacts/release.apk",
            "model_manifest": "artifacts/models.json",
            "license_notices": "artifacts/NOTICES.md",
            "release_notes": "artifacts/RELEASE_NOTES.md",
        }
        artifacts = [
            {"role": role, "path": rel, "sha256": digest(self.root / rel)}
            for role, rel in artifact_paths.items()
        ]
        evidence = []
        for index, check in enumerate(sorted(REQUIRED_CHECKS)):
            rel = f"evidence/{check}.txt"
            path = self.root / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(f"NORYX_CHECK: {check} PASS\n", encoding="utf-8")
            evidence.append({
                "check": check,
                "status": "PASS",
                "application_id": "com.noryx.mobile",
                "captured_at_utc": "2026-12-20T12:00:00Z",
                "command": f"test-command-{index}",
                "exit_code": 0,
                "path": rel,
                "sha256": digest(path),
            })
        return {
            "schema_version": 1,
            "application_id": "com.noryx.mobile",
            "release_version": "1.0.0+1",
            "audit_created_at_utc": "2026-12-20T12:00:00Z",
            "artifacts": artifacts,
            "evidence": evidence,
        }

    def _audit(self):
        self.manifest_path.write_text(json.dumps(self.manifest), encoding="utf-8")
        return audit(self.manifest_path, self.root)

    def test_complete_documentary_bundle_is_ready_for_human_review_not_auto_complete(self):
        report = self._audit()
        self.assertEqual("READY_FOR_FINAL_HUMAN_REVIEW", report["decision"])
        self.assertFalse(report["automatically_certifies_application_complete"])
        self.assertEqual(0, report["summary"]["failed"])

    def test_missing_release_apk_blocks(self):
        self.manifest["artifacts"] = [a for a in self.manifest["artifacts"] if a["role"] != "release_apk"]
        report = self._audit()
        self.assertEqual("BLOCKED", report["decision"])

    def test_missing_required_evidence_blocks(self):
        self.manifest["evidence"] = [e for e in self.manifest["evidence"] if e["check"] != "foreground_launch"]
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_failed_exit_code_blocks(self):
        self.manifest["evidence"][0]["exit_code"] = 1
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_mismatched_application_id_blocks(self):
        self.manifest["evidence"][0]["application_id"] = "com.other.app"
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_stale_or_non_utc_timestamp_blocks(self):
        self.manifest["evidence"][0]["captured_at_utc"] = "2026-12-20T12:00:00"
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_evidence_older_than_seven_days_blocks(self):
        self.manifest["evidence"][0]["captured_at_utc"] = "2026-12-12T11:59:59Z"
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_evidence_from_future_relative_to_audit_blocks(self):
        self.manifest["evidence"][0]["captured_at_utc"] = "2026-12-20T12:00:01Z"
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_missing_exact_log_marker_blocks(self):
        item = self.manifest["evidence"][0]
        path = self.root / item["path"]
        path.write_text("PASS maybe\n", encoding="utf-8")
        item["sha256"] = digest(path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_evidence_digest_mismatch_blocks(self):
        self.manifest["evidence"][0]["sha256"] = "0" * 64
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_artifact_digest_mismatch_blocks(self):
        self.manifest["artifacts"][0]["sha256"] = "0" * 64
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_path_traversal_is_rejected(self):
        self.manifest["artifacts"][0]["path"] = "../source.zip"
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_absolute_windows_path_is_rejected(self):
        self.manifest["artifacts"][0]["path"] = "C:/source.zip"
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_symlink_evidence_path_is_rejected(self):
        target = self.root / "evidence" / "flutter_analyze.txt"
        link = self.root / "evidence" / "alias.txt"
        link.symlink_to(target)
        item = next(e for e in self.manifest["evidence"] if e["check"] == "flutter_analyze")
        item["path"] = "evidence/alias.txt"
        item["sha256"] = digest(target)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_wrong_gradle_application_id_blocks(self):
        source_path = self.root / "artifacts/source.zip"
        self._write_zip(source_path, {
            "root/pubspec.yaml": b"name: x\n", "root/pubspec.lock": b"packages: {}\n",
            "root/lib/main.dart": b"void main(){}", "root/android/app/src/main/AndroidManifest.xml": b"<manifest/>",
            "root/android/app/build.gradle": b"applicationId 'com.other.app'",
        })
        next(a for a in self.manifest["artifacts"] if a["role"] == "flutter_source_zip")["sha256"] = digest(source_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_multiroot_source_archive_blocks(self):
        source_path = self.root / "artifacts/source.zip"
        self._write_zip(source_path, {"one/pubspec.yaml": b"", "two/file.txt": b""})
        next(a for a in self.manifest["artifacts"] if a["role"] == "flutter_source_zip")["sha256"] = digest(source_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_source_archive_with_generated_build_directory_blocks(self):
        source_path = self.root / "artifacts/source.zip"
        self._write_zip(source_path, {
            "root/pubspec.yaml": b"name: x\n", "root/pubspec.lock": b"packages: {}\n",
            "root/lib/main.dart": b"void main(){}", "root/android/app/src/main/AndroidManifest.xml": b"<manifest/>",
            "root/android/app/build.gradle": b"applicationId 'com.noryx.mobile'",
            "root/build/app.apk": b"artifact",
        })
        next(a for a in self.manifest["artifacts"] if a["role"] == "flutter_source_zip")["sha256"] = digest(source_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_source_archive_with_signing_keystore_blocks(self):
        source_path = self.root / "artifacts/source.zip"
        self._write_zip(source_path, {
            "root/pubspec.yaml": b"name: x\n", "root/pubspec.lock": b"packages: {}\n",
            "root/lib/main.dart": b"void main(){}", "root/android/app/src/main/AndroidManifest.xml": b"<manifest/>",
            "root/android/app/build.gradle": b"applicationId 'com.noryx.mobile'",
            "root/android/app/release-key.jks": b"private bytes",
        })
        next(a for a in self.manifest["artifacts"] if a["role"] == "flutter_source_zip")["sha256"] = digest(source_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_oversized_source_text_member_blocks_without_unbounded_read(self):
        source_path = self.root / "artifacts/source.zip"
        self._write_zip(source_path, {
            "root/pubspec.yaml": b"name: x\n", "root/pubspec.lock": b"packages: {}\n",
            "root/lib/main.dart": b"void main(){}", "root/android/app/src/main/AndroidManifest.xml": b"<manifest/>",
            "root/android/app/build.gradle": b"applicationId 'com.noryx.mobile'",
            "root/README.txt": b"x" * (5 * 1024 * 1024 + 1),
        })
        next(a for a in self.manifest["artifacts"] if a["role"] == "flutter_source_zip")["sha256"] = digest(source_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_source_archive_with_private_key_pem_blocks(self):
        source_path = self.root / "artifacts/source.zip"
        self._write_zip(source_path, {
            "root/pubspec.yaml": b"name: x\n", "root/pubspec.lock": b"packages: {}\n",
            "root/lib/main.dart": b"void main(){}", "root/android/app/src/main/AndroidManifest.xml": b"<manifest/>",
            "root/android/app/build.gradle": b"applicationId 'com.noryx.mobile'",
            "root/assets/config.txt": b"-----BEGIN PRIVATE KEY-----\nFAKE\n",
        })
        next(a for a in self.manifest["artifacts"] if a["role"] == "flutter_source_zip")["sha256"] = digest(source_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_source_archive_with_parent_traversal_blocks(self):
        source_path = self.root / "artifacts/source.zip"
        self._write_zip(source_path, {
            "root/pubspec.yaml": b"name: x\n", "root/pubspec.lock": b"packages: {}\n",
            "root/lib/main.dart": b"void main(){}", "root/android/app/src/main/AndroidManifest.xml": b"<manifest/>",
            "root/android/app/build.gradle": b"applicationId 'com.noryx.mobile'",
            "root/../escape.txt": b"escape",
        })
        next(a for a in self.manifest["artifacts"] if a["role"] == "flutter_source_zip")["sha256"] = digest(source_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_source_archive_with_symlink_blocks(self):
        source_path = self.root / "artifacts/source.zip"
        with zipfile.ZipFile(source_path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for name, payload in {
                "root/pubspec.yaml": b"name: x\n", "root/pubspec.lock": b"packages: {}\n",
                "root/lib/main.dart": b"void main(){}", "root/android/app/src/main/AndroidManifest.xml": b"<manifest/>",
                "root/android/app/build.gradle": b"applicationId 'com.noryx.mobile'",
            }.items():
                archive.writestr(name, payload)
            link = zipfile.ZipInfo("root/assets/alias")
            link.create_system = 3
            link.external_attr = (stat.S_IFLNK | 0o777) << 16
            archive.writestr(link, "../main.dart")
        next(a for a in self.manifest["artifacts"] if a["role"] == "flutter_source_zip")["sha256"] = digest(source_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_source_archive_case_insensitive_duplicate_blocks(self):
        source_path = self.root / "artifacts/source.zip"
        self._write_zip(source_path, {
            "root/pubspec.yaml": b"name: x\n", "root/PUBSPEC.YAML": b"name: y\n",
            "root/pubspec.lock": b"packages: {}\n", "root/lib/main.dart": b"void main(){}",
            "root/android/app/src/main/AndroidManifest.xml": b"<manifest/>",
            "root/android/app/build.gradle": b"applicationId 'com.noryx.mobile'",
        })
        next(a for a in self.manifest["artifacts"] if a["role"] == "flutter_source_zip")["sha256"] = digest(source_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_commented_gradle_application_id_cannot_satisfy_identity(self):
        source_path = self.root / "artifacts/source.zip"
        self._write_zip(source_path, {
            "root/pubspec.yaml": b"name: x\n", "root/pubspec.lock": b"packages: {}\n",
            "root/lib/main.dart": b"void main(){}", "root/android/app/src/main/AndroidManifest.xml": b"<manifest/>",
            "root/android/app/build.gradle": b"/* applicationId 'com.noryx.mobile' */\napplicationId 'com.other.app'\n",
        })
        next(a for a in self.manifest["artifacts"] if a["role"] == "flutter_source_zip")["sha256"] = digest(source_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_same_debug_and_release_apk_bytes_blocks(self):
        debug = self.root / "artifacts/debug.apk"
        release = self.root / "artifacts/release.apk"
        release.write_bytes(debug.read_bytes())
        next(a for a in self.manifest["artifacts"] if a["role"] == "release_apk")["sha256"] = digest(release)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_invalid_model_manifest_schema_blocks(self):
        model_path = self.root / "artifacts/models.json"
        model_path.write_text('{"models":[]}', encoding="utf-8")
        next(a for a in self.manifest["artifacts"] if a["role"] == "model_manifest")["sha256"] = digest(model_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_model_entry_requires_provenance_license_and_digest(self):
        model_path = self.root / "artifacts/models.json"
        model_path.write_text(json.dumps({"schema_version":1,"models":[{"model_id":"asr","version":"1","file_name":"model.onnx","sha256":"bad","license":"Apache-2.0","source":"https://example.invalid/model"}]}), encoding="utf-8")
        next(a for a in self.manifest["artifacts"] if a["role"] == "model_manifest")["sha256"] = digest(model_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_model_manifest_rejects_absolute_local_paths(self):
        model_path = self.root / "artifacts/models.json"
        model_path.write_text(json.dumps({"schema_version":1,"models":[{"model_id":"asr","version":"1","file_name":"C:\\Users\\owner\\model.onnx","sha256":"a"*64,"license":"Apache-2.0","source":"https://example.invalid/model"}]}), encoding="utf-8")
        next(a for a in self.manifest["artifacts"] if a["role"] == "model_manifest")["sha256"] = digest(model_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_empty_license_notice_blocks(self):
        notice = self.root / "artifacts/NOTICES.md"
        notice.write_text(" \n\t", encoding="utf-8")
        next(a for a in self.manifest["artifacts"] if a["role"] == "license_notices")["sha256"] = digest(notice)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_corrupt_apk_zip_blocks(self):
        apk_path = self.root / "artifacts/release.apk"
        apk_path.write_bytes(b"not an apk")
        next(a for a in self.manifest["artifacts"] if a["role"] == "release_apk")["sha256"] = digest(apk_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_duplicate_required_artifact_role_blocks(self):
        self.manifest["artifacts"].append(dict(self.manifest["artifacts"][0]))
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_duplicate_evidence_check_blocks(self):
        self.manifest["evidence"].append(dict(self.manifest["evidence"][0]))
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_incorrect_schema_version_is_configuration_error(self):
        self.manifest["schema_version"] = 2
        self.manifest_path.write_text(json.dumps(self.manifest), encoding="utf-8")
        with self.assertRaises(ValueError):
            audit(self.manifest_path, self.root)

    def test_incorrect_release_package_id_is_configuration_error(self):
        self.manifest["application_id"] = "com.other"
        self.manifest_path.write_text(json.dumps(self.manifest), encoding="utf-8")
        with self.assertRaises(ValueError):
            audit(self.manifest_path, self.root)


    def test_source_archive_file_directory_hierarchy_conflict_blocks(self):
        source_path = self.root / "artifacts/source.zip"
        self._write_zip(source_path, {
            "root/pubspec.yaml": b"name: x\n", "root/pubspec.lock": b"packages: {}\n",
            "root/lib/main.dart": b"void main(){}", "root/android/app/src/main/AndroidManifest.xml": b"<manifest/>",
            "root/android/app/build.gradle": b"applicationId 'com.noryx.mobile'",
            "root/assets": b"this is a file, not a directory",
            "root/assets/icon.txt": b"child of a file",
        })
        next(a for a in self.manifest["artifacts"] if a["role"] == "flutter_source_zip")["sha256"] = digest(source_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_apk_zip_traversal_member_blocks(self):
        release_path = self.root / "artifacts/release.apk"
        self._write_zip(release_path, {"classes.dex": b"dex", "../escape.txt": b"outside"})
        next(a for a in self.manifest["artifacts"] if a["role"] == "release_apk")["sha256"] = digest(release_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_case_insensitive_artifact_path_collision_blocks(self):
        release_notes = next(a for a in self.manifest["artifacts"] if a["role"] == "release_notes")
        release_notes["path"] = "ARTIFACTS/SOURCE.ZIP"
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_evidence_path_cannot_alias_artifact_on_windows(self):
        evidence = self.manifest["evidence"][0]
        evidence["path"] = "ARTIFACTS/SOURCE.ZIP"
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_manifest_symlink_is_rejected(self):
        target = self.root / "real-manifest.json"
        target.write_text(json.dumps(self.manifest), encoding="utf-8")
        link = self.root / "linked-manifest.json"
        link.symlink_to(target)
        with self.assertRaises(ValueError):
            audit(link, self.root)

    def test_manifest_outside_release_root_is_rejected(self):
        outside = Path(self.temp.name).parent / (Path(self.temp.name).name + "-outside.json")
        try:
            outside.write_text(json.dumps(self.manifest), encoding="utf-8")
            with self.assertRaises(ValueError):
                audit(outside, self.root)
        finally:
            outside.unlink(missing_ok=True)

    def test_oversized_model_manifest_blocks(self):
        model_path = self.root / "artifacts/models.json"
        model_path.write_bytes(b" " * (10 * 1024 * 1024 + 1))
        next(a for a in self.manifest["artifacts"] if a["role"] == "model_manifest")["sha256"] = digest(model_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_oversized_release_notes_block(self):
        notes = self.root / "artifacts/RELEASE_NOTES.md"
        notes.write_bytes(b"x" * (5 * 1024 * 1024 + 1))
        next(a for a in self.manifest["artifacts"] if a["role"] == "release_notes")["sha256"] = digest(notes)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_oversized_evidence_log_blocks(self):
        evidence = self.manifest["evidence"][0]
        path = self.root / evidence["path"]
        path.write_bytes(b"NORYX_CHECK: " + evidence["check"].encode("utf-8") + b" PASS\n" + b"x" * (16 * 1024 * 1024 + 1))
        evidence["sha256"] = digest(path)
        self.assertEqual("BLOCKED", self._audit()["decision"])


    def test_boolean_exit_code_is_not_accepted_as_integer_zero(self):
        self.manifest["evidence"][0]["exit_code"] = False
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_boolean_release_schema_version_is_rejected(self):
        self.manifest["schema_version"] = True
        self.manifest_path.write_text(json.dumps(self.manifest), encoding="utf-8")
        with self.assertRaises(ValueError):
            audit(self.manifest_path, self.root)

    def test_boolean_model_schema_version_is_rejected(self):
        model_path = self.root / "artifacts/models.json"
        model_path.write_text('{"schema_version":true,"models":[]}', encoding="utf-8")
        next(a for a in self.manifest["artifacts"] if a["role"] == "model_manifest")["sha256"] = digest(model_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_model_filename_rejects_windows_reserved_name(self):
        model_path = self.root / "artifacts/models.json"
        model = {"model_id":"asr","version":"1","file_name":"CON.onnx","sha256":"a"*64,"license":"Apache-2.0","source":"https://example.invalid/model"}
        model_path.write_text(json.dumps({"schema_version":1,"models":[model]}), encoding="utf-8")
        next(a for a in self.manifest["artifacts"] if a["role"] == "model_manifest")["sha256"] = digest(model_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_model_filenames_must_be_unique_case_insensitively(self):
        model_path = self.root / "artifacts/models.json"
        base = {"version":"1","sha256":"a"*64,"license":"Apache-2.0","source":"https://example.invalid/model"}
        models = [dict(base, model_id="asr_en", file_name="model.onnx"), dict(base, model_id="asr_hi", file_name="MODEL.ONNX")]
        model_path.write_text(json.dumps({"schema_version":1,"models":models}), encoding="utf-8")
        next(a for a in self.manifest["artifacts"] if a["role"] == "model_manifest")["sha256"] = digest(model_path)
        self.assertEqual("BLOCKED", self._audit()["decision"])

    def test_cli_writes_ready_report_and_returns_zero(self):
        self.manifest_path.write_text(json.dumps(self.manifest), encoding="utf-8")
        output = io.StringIO()
        with redirect_stdout(output):
            code = main(["audit", "--root", str(self.root), "--manifest", "release-manifest.json", "--out", "reports/m017.json"])
        report = json.loads((self.root / "reports/m017.json").read_text(encoding="utf-8"))
        self.assertEqual(0, code)
        self.assertEqual("READY_FOR_FINAL_HUMAN_REVIEW", report["decision"])

    def test_cli_writes_blocked_report_and_returns_two(self):
        self.manifest["evidence"] = []
        self.manifest_path.write_text(json.dumps(self.manifest), encoding="utf-8")
        output = io.StringIO()
        with redirect_stdout(output):
            code = main(["audit", "--root", str(self.root), "--manifest", "release-manifest.json", "--out", "reports/m017.json"])
        report = json.loads((self.root / "reports/m017.json").read_text(encoding="utf-8"))
        self.assertEqual(2, code)
        self.assertEqual("BLOCKED", report["decision"])

    def test_cli_invalid_manifest_returns_one_without_claiming_blocked_audit(self):
        self.manifest["schema_version"] = 2
        self.manifest_path.write_text(json.dumps(self.manifest), encoding="utf-8")
        output = io.StringIO()
        with redirect_stderr(output):
            code = main(["audit", "--root", str(self.root), "--manifest", "release-manifest.json", "--out", "reports/m017.json"])
        self.assertEqual(1, code)
        self.assertIn("schema_version", output.getvalue())
        self.assertFalse((self.root / "reports/m017.json").exists())


    def test_required_evidence_covers_each_application_milestone(self):
        expected = {
            "m011_cross_language_voice_evaluation",
            "m012_offline_voice_lifecycle",
            "m013_local_model_runtime",
            "m014_local_data_migration",
            "m015_cloud_consent_and_gmail_oauth",
            "m016_action_confirmation_biometric",
            "m016_runtime_permission_paths",
            "m017_upgrade_preservation",
            "dependency_license_audit",
        }
        self.assertTrue(expected.issubset(REQUIRED_CHECKS))

    def test_missing_milestone_specific_evidence_blocks_release(self):
        for check in (
            "m011_cross_language_voice_evaluation",
            "m012_offline_voice_lifecycle",
            "m013_local_model_runtime",
            "m014_local_data_migration",
            "m015_cloud_consent_and_gmail_oauth",
            "m016_action_confirmation_biometric",
            "m016_runtime_permission_paths",
            "m017_upgrade_preservation",
            "dependency_license_audit",
        ):
            with self.subTest(check=check):
                original = self.manifest["evidence"]
                self.manifest["evidence"] = [item for item in original if item["check"] != check]
                self.assertEqual("BLOCKED", self._audit()["decision"])
                self.manifest["evidence"] = original



if __name__ == "__main__":
    unittest.main()
