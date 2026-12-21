from __future__ import annotations

import contextlib
import io
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path
import zipfile

from tooling.acceptance_tools import (
    CommandResult,
    discover_realme_device,
    main,
    parse_aapt_badging,
    parse_adb_devices,
    run_command,
    run_device_acceptance,
    select_usb_device,
    validate_device_apk_compatibility,
    verify_apk,
)


BADGING = """package: name='com.noryx.mobile' versionCode='1' versionName='0.1.0' platformBuildVersionName='16'
sdkVersion:'26'
targetSdkVersion:'35'
native-code: 'arm64-v8a' 'armeabi-v7a'
"""


class FakeRunner:
    def __init__(self, responses: dict[tuple[str, ...], CommandResult] | None = None):
        self.responses = responses or {}
        self.calls: list[tuple[str, ...]] = []

    def __call__(self, args):
        command = tuple(str(value) for value in args)
        self.calls.append(command)
        exact = self.responses.get(command)
        if exact is not None:
            return exact
        if command[:3] == ("adb", "devices", "-l"):
            return CommandResult(0, "List of devices attached\nR58M123ABC\tdevice usb:1-1 product:RMX device:RE5C\n")
        if "getprop" in command:
            key = command[-1]
            values = {
                "ro.product.manufacturer": "realme",
                "ro.product.brand": "realme",
                "ro.product.model": "RMX1234",
                "ro.product.device": "RE5C",
                "ro.build.version.release": "16",
                "ro.build.version.sdk": "36",
                "ro.product.cpu.abi": "arm64-v8a",
                "ro.product.cpu.abilist": "arm64-v8a,armeabi-v7a",
                "ro.soc.model": "Test SoC",
                "ro.board.platform": "testboard",
                "ro.kernel.qemu": "0",
            }
            return CommandResult(0, values.get(key, ""))
        if command[-4:-1] == ("shell", "pm", "path"):
            return CommandResult(0, "package:/data/app/com.noryx.mobile/base.apk")
        if "monkey" in command:
            return CommandResult(0, "Events injected: 1")
        return CommandResult(0, "test snapshot")


class AcceptanceToolTests(unittest.TestCase):
    def test_parse_aapt_badging(self):
        result = parse_aapt_badging(BADGING)
        self.assertEqual(result["package"], "com.noryx.mobile")
        self.assertEqual(result["min_sdk"], "26")
        self.assertEqual(result["target_sdk"], "35")
        self.assertEqual(result["native_code"], ["arm64-v8a", "armeabi-v7a"])

    def test_parse_aapt_badging_rejects_missing_sdk_fields(self):
        with self.assertRaisesRegex(ValueError, "missing sdkVersion"):
            parse_aapt_badging("package: name='com.noryx.mobile'\n")

    def test_device_apk_compatibility_accepts_api_and_matching_native_abi(self):
        device = {"api": "36", "abi": "arm64-v8a", "abis": "arm64-v8a,armeabi-v7a"}
        metadata = {"min_sdk": "26", "native_code": ["arm64-v8a", "armeabi-v7a"]}
        result = validate_device_apk_compatibility(device, metadata)
        self.assertEqual(result["device_api"], 36)
        self.assertEqual(result["native_abi_check"], "compatible")

    def test_device_apk_compatibility_rejects_api_below_minimum(self):
        with self.assertRaisesRegex(RuntimeError, "below APK minSdk"):
            validate_device_apk_compatibility(
                {"api": "25", "abis": "arm64-v8a"},
                {"min_sdk": "26", "native_code": ["arm64-v8a"]},
            )

    def test_device_apk_compatibility_rejects_unknown_api(self):
        with self.assertRaisesRegex(RuntimeError, "API level is unavailable"):
            validate_device_apk_compatibility(
                {"api": "", "abis": "arm64-v8a"},
                {"min_sdk": "26", "native_code": ["arm64-v8a"]},
            )

    def test_device_apk_compatibility_rejects_mismatched_native_abi(self):
        with self.assertRaisesRegex(RuntimeError, "No compatible native ABI"):
            validate_device_apk_compatibility(
                {"api": "36", "abis": "x86,x86_64"},
                {"min_sdk": "26", "native_code": ["arm64-v8a", "armeabi-v7a"]},
            )

    def test_device_apk_compatibility_rejects_unknown_device_abi_for_native_apk(self):
        with self.assertRaisesRegex(RuntimeError, "ABI list is unavailable"):
            validate_device_apk_compatibility(
                {"api": "36", "abis": ""},
                {"min_sdk": "26", "native_code": ["arm64-v8a"]},
            )

    def test_command_timeout_is_sanitized_and_fail_closed(self):
        with patch(
            "tooling.acceptance_tools.subprocess.run",
            side_effect=subprocess.TimeoutExpired(cmd=["adb", "-s", "PRIVATE-SERIAL"], timeout=180),
        ):
            with self.assertRaisesRegex(RuntimeError, "adb exceeded the 180-second command timeout") as error:
                run_command(["adb", "-s", "PRIVATE-SERIAL", "devices", "-l"])
        self.assertNotIn("PRIVATE-SERIAL", str(error.exception))

    def test_verify_apk_checks_metadata_signature_and_alignment(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            apk = root / "app-debug.apk"
            with zipfile.ZipFile(apk, "w") as archive:
                archive.writestr("AndroidManifest.xml", b"binary-manifest")
                archive.writestr("classes.dex", b"dex" * 30000)
            sdk = root / "sdk"
            build_tools = sdk / "build-tools" / "36.0.0"
            build_tools.mkdir(parents=True)
            for tool in ("aapt", "apksigner", "zipalign"):
                (build_tools / tool).write_text("stub", encoding="utf-8")
            runner = FakeRunner({
                (str(build_tools / "aapt"), "dump", "badging", str(apk.resolve())): CommandResult(0, BADGING),
                (str(build_tools / "apksigner"), "verify", "--verbose", "--print-certs", str(apk.resolve())): CommandResult(0, "Signer #1 certificate SHA-256 digest: abc"),
                (str(build_tools / "zipalign"), "-c", "-v", "4", str(apk.resolve())): CommandResult(0, "Verification successful"),
            })
            result = verify_apk(apk, sdk, runner=runner)
            self.assertEqual(result["package"], "com.noryx.mobile")
            self.assertEqual(result["sha256"].__len__(), 64)
            self.assertTrue(result["signature_verified"])
            self.assertTrue(result["zipaligned"])
            self.assertEqual(len(runner.calls), 3)

    def test_verify_apk_rejects_wrong_package_before_signature_check(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            apk = root / "wrong.apk"
            with zipfile.ZipFile(apk, "w") as archive:
                archive.writestr("AndroidManifest.xml", b"manifest")
                archive.writestr("classes.dex", b"x" * 70000)
            sdk = root / "sdk"
            build_tools = sdk / "build-tools" / "36.0.0"
            build_tools.mkdir(parents=True)
            for tool in ("aapt", "apksigner", "zipalign"):
                (build_tools / tool).write_text("stub", encoding="utf-8")
            badging = BADGING.replace("com.noryx.mobile", "com.example.other")
            runner = FakeRunner({
                (str(build_tools / "aapt"), "dump", "badging", str(apk.resolve())): CommandResult(0, badging),
            })
            with self.assertRaisesRegex(ValueError, "package mismatch"):
                verify_apk(apk, sdk, runner=runner)
            self.assertEqual(len(runner.calls), 1)

    def test_verify_apk_rejects_corrupt_zip(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            apk = root / "broken.apk"
            apk.write_bytes(b"not a zip" + b"x" * 70000)
            with self.assertRaises((zipfile.BadZipFile, ValueError)):
                verify_apk(apk, root)

    def test_adb_device_parser_only_returns_authorized_devices(self):
        output = """List of devices attached
ABC unauthorized usb:1-2
DEF offline usb:1-3
GHI device usb:1-4 product:RMX
emulator-5554 device transport_id:7
"""
        devices = parse_adb_devices(output)
        self.assertEqual([item["serial"] for item in devices], ["GHI", "emulator-5554"])

    def test_select_usb_device_rejects_network_transport(self):
        with self.assertRaisesRegex(RuntimeError, "not identified as USB"):
            select_usb_device("List of devices attached\n192.0.2.1:5555 device\n")

    def test_select_usb_device_rejects_multiple_authorized_devices(self):
        with self.assertRaisesRegex(RuntimeError, "Multiple authorized"):
            select_usb_device("List of devices attached\nA device usb:1-1\nB device usb:1-2\n")

    def test_select_usb_device_accepts_exact_serial_among_multiple_targets(self):
        selected = select_usb_device(
            "List of devices attached\nA device usb:1-1\nB device usb:1-2\n", serial="B"
        )
        self.assertEqual(selected["serial"], "B")

    def test_select_usb_device_rejects_emulator(self):
        with self.assertRaisesRegex(RuntimeError, "Emulators"):
            select_usb_device("List of devices attached\nemulator-5554 device usb:1-1\n")

    def test_discovery_requires_realme_and_never_returns_report_serial(self):
        runner = FakeRunner()
        props = discover_realme_device(runner=runner)
        self.assertEqual(props["model"], "RMX1234")
        self.assertEqual(props["manufacturer"], "realme")
        self.assertEqual(props["serial"], "R58M123ABC")

    def test_discovery_rejects_non_realme(self):
        runner = FakeRunner()
        original = runner.responses
        runner.responses = {
            ("adb", "-s", "R58M123ABC", "shell", "getprop", "ro.product.manufacturer"): CommandResult(0, "Google"),
            ("adb", "-s", "R58M123ABC", "shell", "getprop", "ro.product.brand"): CommandResult(0, "google"),
            ("adb", "-s", "R58M123ABC", "shell", "getprop", "ro.product.model"): CommandResult(0, "Pixel 9"),
        }
        with self.assertRaisesRegex(RuntimeError, "not verified as realme"):
            discover_realme_device(runner=runner)
        self.assertIsNotNone(original)

    def test_read_only_device_run_never_installs_or_launches(self):
        with tempfile.TemporaryDirectory() as temporary:
            runner = FakeRunner()
            report = run_device_acceptance(output_dir=Path(temporary), runner=runner)
            self.assertTrue(report.is_file())
            self.assertIn("ADB serial: intentionally omitted", report.read_text(encoding="utf-8"))
            for artifact in Path(temporary).rglob("*"):
                if artifact.is_file():
                    self.assertNotIn("R58M123ABC", artifact.read_text(encoding="utf-8", errors="replace"))
            self.assertFalse(any("install" in call for call in runner.calls))
            self.assertFalse(any("monkey" in call for call in runner.calls))

    def test_device_launch_requires_installed_package(self):
        with tempfile.TemporaryDirectory() as temporary:
            runner = FakeRunner({
                ("adb", "-s", "R58M123ABC", "shell", "pm", "path", "com.noryx.mobile"): CommandResult(0, ""),
            })
            with self.assertRaisesRegex(RuntimeError, "is not installed"):
                run_device_acceptance(output_dir=Path(temporary), launch=True, runner=runner)
            self.assertFalse(any("monkey" in call for call in runner.calls))

    def test_device_launch_only_after_package_path_confirmation(self):
        with tempfile.TemporaryDirectory() as temporary:
            runner = FakeRunner()
            report = run_device_acceptance(output_dir=Path(temporary), launch=True, runner=runner)
            self.assertTrue(report.is_file())
            self.assertTrue(any("monkey" in call for call in runner.calls))
            self.assertTrue(any("logcat" in call for call in runner.calls))

    def test_cli_install_requires_verified_apk_then_installs_and_checks_package(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            apk = root / "app-debug.apk"
            with zipfile.ZipFile(apk, "w") as archive:
                archive.writestr("AndroidManifest.xml", b"binary-manifest")
                archive.writestr("classes.dex", b"dex" * 30000)
            sdk = root / "sdk"
            build_tools = sdk / "build-tools" / "36.0.0"
            build_tools.mkdir(parents=True)
            for tool in ("aapt", "apksigner", "zipalign"):
                (build_tools / tool).write_text("stub", encoding="utf-8")
            runner = FakeRunner({
                (str(build_tools / "aapt"), "dump", "badging", str(apk.resolve())): CommandResult(0, BADGING),
                (str(build_tools / "apksigner"), "verify", "--verbose", "--print-certs", str(apk.resolve())): CommandResult(0, "verified signer"),
                (str(build_tools / "zipalign"), "-c", "-v", "4", str(apk.resolve())): CommandResult(0, "Verification successful"),
                ("adb", "-s", "R58M123ABC", "install", "-r", str(apk.resolve())): CommandResult(0, "Success"),
            })
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                result = main([
                    "device", "--apk", str(apk), "--sdk-root", str(sdk),
                    "--install", "--output-dir", str(root / "device-report"),
                ], runner=runner)
            self.assertEqual(result, 0, output.getvalue())
            install_index = next(i for i, call in enumerate(runner.calls) if "install" in call)
            self.assertLess(install_index, len(runner.calls) - 1)
            self.assertTrue(any(call[-4:] == ("shell", "pm", "path", "com.noryx.mobile") for call in runner.calls))
            self.assertTrue((root / "device-report" / "DEVICE_ACCEPTANCE.md").is_file())

    def test_cli_install_rejects_incompatible_device_before_adb_install(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            apk = root / "app-debug.apk"
            with zipfile.ZipFile(apk, "w") as archive:
                archive.writestr("AndroidManifest.xml", b"binary-manifest")
                archive.writestr("classes.dex", b"dex" * 30000)
            sdk = root / "sdk"
            build_tools = sdk / "build-tools" / "36.0.0"
            build_tools.mkdir(parents=True)
            for tool in ("aapt", "apksigner", "zipalign"):
                (build_tools / tool).write_text("stub", encoding="utf-8")
            responses = {
                (str(build_tools / "aapt"), "dump", "badging", str(apk.resolve())): CommandResult(0, BADGING),
                (str(build_tools / "apksigner"), "verify", "--verbose", "--print-certs", str(apk.resolve())): CommandResult(0, "verified signer"),
                (str(build_tools / "zipalign"), "-c", "-v", "4", str(apk.resolve())): CommandResult(0, "Verification successful"),
                ("adb", "-s", "R58M123ABC", "shell", "getprop", "ro.build.version.sdk"): CommandResult(0, "25"),
            }
            runner = FakeRunner(responses)
            output = io.StringIO()
            with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
                result = main([
                    "device", "--apk", str(apk), "--sdk-root", str(sdk), "--install",
                    "--output-dir", str(root / "device-report"),
                ], runner=runner)
            self.assertEqual(result, 2, output.getvalue())
            self.assertIn("below APK minSdk", output.getvalue())
            self.assertFalse(any("install" in call for call in runner.calls))

    def test_cli_install_rejects_native_abi_mismatch_before_adb_install(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            apk = root / "app-debug.apk"
            with zipfile.ZipFile(apk, "w") as archive:
                archive.writestr("AndroidManifest.xml", b"binary-manifest")
                archive.writestr("classes.dex", b"dex" * 30000)
            sdk = root / "sdk"
            build_tools = sdk / "build-tools" / "36.0.0"
            build_tools.mkdir(parents=True)
            for tool in ("aapt", "apksigner", "zipalign"):
                (build_tools / tool).write_text("stub", encoding="utf-8")
            responses = {
                (str(build_tools / "aapt"), "dump", "badging", str(apk.resolve())): CommandResult(0, BADGING),
                (str(build_tools / "apksigner"), "verify", "--verbose", "--print-certs", str(apk.resolve())): CommandResult(0, "verified signer"),
                (str(build_tools / "zipalign"), "-c", "-v", "4", str(apk.resolve())): CommandResult(0, "Verification successful"),
                ("adb", "-s", "R58M123ABC", "shell", "getprop", "ro.product.cpu.abi"): CommandResult(0, "x86"),
                ("adb", "-s", "R58M123ABC", "shell", "getprop", "ro.product.cpu.abilist"): CommandResult(0, "x86,x86_64"),
            }
            runner = FakeRunner(responses)
            output = io.StringIO()
            with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
                result = main([
                    "device", "--apk", str(apk), "--sdk-root", str(sdk), "--install",
                    "--output-dir", str(root / "device-report"),
                ], runner=runner)
            self.assertEqual(result, 2, output.getvalue())
            self.assertIn("No compatible native ABI", output.getvalue())
            self.assertFalse(any("install" in call for call in runner.calls))

    def test_cli_does_not_install_without_explicit_flag(self):
        with tempfile.TemporaryDirectory() as temporary:
            runner = FakeRunner()
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                result = main(["device", "--output-dir", temporary], runner=runner)
            self.assertEqual(result, 0, output.getvalue())
            self.assertFalse(any("install" in call for call in runner.calls))


if __name__ == "__main__":
    unittest.main(verbosity=2)
