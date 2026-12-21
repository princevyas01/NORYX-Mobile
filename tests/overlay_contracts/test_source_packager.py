import importlib.util
import json
import os
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

MODULE_PATH = Path(__file__).resolve().parents[1] / "tools" / "noryx_source_packager.py"
SPEC = importlib.util.spec_from_file_location("noryx_source_packager", MODULE_PATH)
PACKAGER = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = PACKAGER
SPEC.loader.exec_module(PACKAGER)


def make_project(root: Path, app_id: str = "com.noryx.mobile") -> Path:
    (root / "pubspec.yaml").parent.mkdir(parents=True, exist_ok=True)
    (root / "pubspec.yaml").write_text("name: noryx\n", encoding="utf-8")
    (root / "pubspec.lock").write_text("# generated lock\n", encoding="utf-8")
    (root / "lib").mkdir()
    (root / "lib" / "main.dart").write_text("void main() {}\n", encoding="utf-8")
    gradle = root / "android" / "app"
    gradle.mkdir(parents=True)
    (gradle / "build.gradle").write_text(
        f"android {{\n  defaultConfig {{\n    applicationId '{app_id}'\n  }}\n}}\n",
        encoding="utf-8",
    )
    manifest = root / "android" / "app" / "src" / "main"
    manifest.mkdir(parents=True)
    (manifest / "AndroidManifest.xml").write_text("<manifest package='com.noryx.mobile' />\n", encoding="utf-8")
    wrapper = root / "android" / "gradle" / "wrapper"
    wrapper.mkdir(parents=True)
    (root / "android" / "gradlew").write_text("#!/bin/sh\n", encoding="utf-8")
    (wrapper / "gradle-wrapper.jar").write_bytes(b"test wrapper marker")
    return root


class SourcePackagerTests(unittest.TestCase):
    def test_inspect_accepts_complete_expected_package(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = make_project(Path(tmp) / "app")
            result = PACKAGER.inspect_project(project)
            self.assertTrue(result["readyForPackaging"])
            self.assertEqual(result["applicationId"], "com.noryx.mobile")
            self.assertGreaterEqual(result["filesScanned"], 6)

    def test_wrong_application_id_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = make_project(Path(tmp) / "app", "com.example.other")
            result = PACKAGER.inspect_project(project)
            self.assertFalse(result["readyForPackaging"])
            self.assertIn("WRONG_APPLICATION_ID", {x["code"] for x in result["findings"]})

    def test_missing_pubspec_lock_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = make_project(Path(tmp) / "app")
            (project / "pubspec.lock").unlink()
            result = PACKAGER.inspect_project(project)
            self.assertFalse(result["readyForPackaging"])
            self.assertIn("FLUTTER_LOCKFILE", {x["code"] for x in result["findings"]})

    def test_missing_project_returns_structured_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            result = PACKAGER.inspect_project(Path(tmp) / "missing")
            self.assertFalse(result["readyForPackaging"])
            codes = {x["code"] for x in result["findings"]}
            self.assertIn("SOURCE_ROOT_MISSING", codes)

    def test_google_api_key_like_content_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = make_project(Path(tmp) / "app")
            (project / "lib" / "leaked.dart").write_text(
                'const key = "AIza' + "A" * 35 + '";\n',
                encoding="utf-8",
            )
            result = PACKAGER.inspect_project(project)
            self.assertFalse(result["readyForPackaging"])
            self.assertIn("POSSIBLE_SECRET", {x["code"] for x in result["findings"]})

    def test_local_key_file_is_excluded_with_warning(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = make_project(Path(tmp) / "app")
            (project / "android" / "key.properties").write_text("storePassword=secret\n", encoding="utf-8")
            result = PACKAGER.inspect_project(project)
            self.assertTrue(result["readyForPackaging"])
            self.assertIn("SECRET_FILE_EXCLUDED", {x["code"] for x in result["findings"]})

    def test_package_creates_crc_checked_manifest_and_checksums(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = make_project(Path(tmp) / "app")
            out = Path(tmp) / "deliverables" / "noryx-source.zip"
            result = PACKAGER.package_project(project, out)
            self.assertEqual(result["status"], "PASS")
            self.assertTrue(Path(result["checksumFile"]).is_file())
            with zipfile.ZipFile(out) as archive:
                self.assertIsNone(archive.testzip())
                manifest = json.loads(archive.read("NORYX_SOURCE/SOURCE_MANIFEST.json"))
                self.assertEqual(manifest["applicationId"], "com.noryx.mobile")
                self.assertEqual(manifest["releaseStatus"], "SOURCE_BUNDLE_ONLY_NOT_A_BUILD_OR_RELEASE_ATTESTATION")
                self.assertIn("NORYX_SOURCE/lib/main.dart", archive.namelist())

    def test_output_inside_source_root_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = make_project(Path(tmp) / "app")
            with self.assertRaises(RuntimeError):
                PACKAGER.package_project(project, project / "output.zip")

    def test_symlink_file_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = make_project(Path(tmp) / "app")
            target = project / "lib" / "main.dart"
            link = project / "lib" / "linked.dart"
            try:
                link.symlink_to(target)
            except (OSError, NotImplementedError):
                self.skipTest("Symlinks are not available on this host")
            result = PACKAGER.inspect_project(project)
            self.assertFalse(result["readyForPackaging"])
            self.assertIn("SYMLINK_FILE", {x["code"] for x in result["findings"]})


if __name__ == "__main__":
    unittest.main()
