"""Unit tests for the source-only archive packager (stdlib unittest)."""
from __future__ import annotations

import hashlib
import importlib.util
from pathlib import Path
import tempfile
import unittest
import zipfile

MODULE_PATH = Path(__file__).with_name("package_source.py")
SPEC = importlib.util.spec_from_file_location("noryx_package_source", MODULE_PATH)
assert SPEC is not None and SPEC.loader is not None
package_source = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(package_source)


class SourcePackagerTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(prefix="noryx-package-test-")
        self.base = Path(self.temp.name)
        self.root = self.base / "project"
        self.root.mkdir()
        self.previous_root = package_source.ROOT
        package_source.ROOT = self.root
        (self.root / "lib").mkdir()
        (self.root / "lib/main.dart").write_text("void main() {}\n", encoding="utf-8")
        (self.root / "README.md").write_text("NORYX source test\n", encoding="utf-8")

    def tearDown(self) -> None:
        package_source.ROOT = self.previous_root
        self.temp.cleanup()

    def test_excludes_secrets_models_build_outputs_and_nested_archives(self) -> None:
        excluded = [
            ".env.production", "local.properties", "credentials.json",
            "client_secret_123.json", "google-services.json", "token.json",
            "private.pem", "signing.p12", "model.onnx", "model.gguf",
            "debug.apk", "older.zip", "runtime.db", "diagnostics.log",
            "signature.p8", "archive.sha256",
        ]
        for name in excluded:
            file = self.root / name
            file.write_text("must not be packaged", encoding="utf-8")
            self.assertTrue(package_source.is_excluded(file), name)

    def test_excludes_generated_directories(self) -> None:
        for directory in (".git", "build", ".dart_tool", ".gradle", "node_modules", "__pycache__"):
            item = self.root / directory / "payload.txt"
            item.parent.mkdir(parents=True, exist_ok=True)
            item.write_text("generated", encoding="utf-8")
            self.assertTrue(package_source.is_excluded(item), directory)

    def test_excludes_symbolic_links(self) -> None:
        target = self.base / "outside-secret.txt"
        target.write_text("not part of project", encoding="utf-8")
        link = self.root / "lib/linked-secret.txt"
        try:
            link.symlink_to(target)
        except (OSError, NotImplementedError):
            self.skipTest("symlink creation is unavailable on this platform")
        self.assertTrue(package_source.is_excluded(link))

    def test_zip_contains_exact_hash_manifest_and_has_valid_crc(self) -> None:
        output = self.base / "release" / "noryx.zip"
        count, digest = package_source.write_zip(output)
        self.assertTrue(output.is_file())
        self.assertEqual(count, 3)  # README, Dart source, manifest
        with zipfile.ZipFile(output) as archive:
            self.assertIsNone(archive.testzip())
            manifest = archive.read(package_source.MANIFEST_NAME).decode("utf-8").splitlines()
            self.assertEqual(len(manifest), 2)
            for row in manifest:
                expected, name = row.split("  ", 1)
                actual = hashlib.sha256(archive.read(name)).hexdigest()
                self.assertEqual(actual, expected, name)
            self.assertNotIn("SOURCE_ARCHIVE_MANIFEST.sha256", {line.split("  ", 1)[-1] for line in manifest})
        sidecar = output.with_suffix(output.suffix + ".sha256")
        self.assertEqual(sidecar.read_text(encoding="ascii"), f"{digest}  {output.name}\n")

    def test_archive_preserves_executable_mode_for_launchers(self) -> None:
        launcher = self.root / "tooling/run.sh"
        launcher.parent.mkdir(parents=True)
        launcher.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        launcher.chmod(0o755)
        output = self.base / "release" / "permissions.zip"
        package_source.write_zip(output)
        with zipfile.ZipFile(output) as archive:
            info = archive.getinfo("tooling/run.sh")
            mode = (info.external_attr >> 16) & 0o777
            self.assertEqual(mode, 0o755)
            source_mode = (archive.getinfo("lib/main.dart").external_attr >> 16) & 0o777
            manifest_mode = (archive.getinfo(package_source.MANIFEST_NAME).external_attr >> 16) & 0o777
            self.assertEqual(source_mode, 0o644)
            self.assertEqual(manifest_mode, 0o644)

    def test_archive_is_reproducible(self) -> None:
        first = self.base / "one.zip"
        second = self.base / "two.zip"
        _, first_hash = package_source.write_zip(first)
        (self.root / "README.md").touch()
        _, second_hash = package_source.write_zip(second)
        self.assertEqual(first_hash, second_hash)
        self.assertEqual(first.read_bytes(), second.read_bytes())

    def test_refuses_output_inside_project(self) -> None:
        with self.assertRaisesRegex(ValueError, "outside the source workspace"):
            package_source.write_zip(self.root / "release.zip")


if __name__ == "__main__":
    unittest.main(verbosity=2)
