from __future__ import annotations

import ast
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import noryx_recovery as nr  # noqa: E402


class CompatibilityTests(unittest.TestCase):
    def test_tool_syntax_parses_with_python_310_grammar(self):
        source = (Path(__file__).resolve().parents[1] / "tools" / "noryx_recovery.py").read_text(encoding="utf-8")
        ast.parse(source, filename="noryx_recovery.py", feature_version=(3, 10))


class GradleIdentityTests(unittest.TestCase):
    def test_kotlin_application_id(self):
        text = 'defaultConfig { applicationId = "com.noryx.mobile" }'
        self.assertEqual(nr.parse_gradle_application_ids(text), [nr.APP_ID])

    def test_groovy_application_id(self):
        text = "defaultConfig { applicationId 'com.noryx.mobile' }"
        self.assertEqual(nr.parse_gradle_application_ids(text), [nr.APP_ID])

    def test_namespace_is_not_application_id(self):
        text = 'android { namespace = "com.noryx.mobile" }'
        self.assertEqual(nr.parse_gradle_application_ids(text), [])

    def test_package_id_suffix_is_not_treated_as_exact_match(self):
        text = 'defaultConfig { applicationId = "com.noryx.mobile.preview" }'
        self.assertEqual(nr.parse_gradle_application_ids(text), ["com.noryx.mobile.preview"])

    def test_comment_only_application_id_is_not_accepted(self):
        text = '''android {
  // defaultConfig { applicationId = "com.noryx.mobile" }
  /* applicationId "com.noryx.mobile" */
  defaultConfig { applicationId = "com.example.other" }
}'''
        self.assertEqual(nr.parse_gradle_application_ids(text), ["com.example.other"])


class ProjectInspectionTests(unittest.TestCase):
    def make_project(self, root: Path, app_id: str = nr.APP_ID) -> Path:
        (root / "lib").mkdir(parents=True)
        (root / "android/app/src/main").mkdir(parents=True)
        (root / "pubspec.yaml").write_text("name: noryx_mobile\n", encoding="utf-8")
        (root / "pubspec.lock").write_text("packages: {}\n", encoding="utf-8")
        (root / "lib/main.dart").write_text("void main() {}\n", encoding="utf-8")
        (root / "android/app/src/main/AndroidManifest.xml").write_text(
            f'<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="{app_id}"><application /></manifest>',
            encoding="utf-8",
        )
        (root / "android/app/build.gradle.kts").write_text(
            f'android {{ namespace = "com.noryx.mobile"; defaultConfig {{ applicationId = "{app_id}" }} }}',
            encoding="utf-8",
        )
        return root

    def test_valid_project_requires_exact_application_id(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = self.make_project(Path(tmp))
            result = nr.inspect_project(root)
            self.assertTrue(result["valid_noryx_source"])
            self.assertTrue(result["application_id_exact_match"])

    def test_wrong_project_is_rejected_even_with_noryx_namespace(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = self.make_project(Path(tmp), "com.example.other")
            result = nr.inspect_project(root)
            self.assertFalse(result["valid_noryx_source"])
            self.assertIn("com.example.other", result["gradle_application_ids"])

    def test_zip_metadata_scan_detects_only_noryx(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = self.make_project(Path(tmp) / "noryx_mobile")
            archive = Path(tmp) / "noryx_backup.zip"
            with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED) as zf:
                for file in project.rglob("*"):
                    if file.is_file():
                        zf.write(file, file.relative_to(Path(tmp)))
            result = nr.inspect_zip(archive)
            self.assertTrue(result["valid_noryx_archive"])
            self.assertIn("pubspec.yaml", result["matched_files"])

    def test_corrupt_apk_fails_container_inspection_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            apk = Path(tmp) / "bad.apk"
            apk.write_bytes(b"not a zip archive")
            metadata, commands = nr.inspect_apk(apk, {})
            self.assertFalse(metadata["zip_container_valid"])
            self.assertIsNone(metadata["abis"])
            self.assertIn("zip_container_error", metadata)

    def test_scan_marks_permission_errors_as_incomplete(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            def fake_walk(path, onerror=None):
                if onerror:
                    onerror(PermissionError("access denied", str(root / "private")))
                yield str(root), [], []
            with mock.patch.object(nr.os, "walk", side_effect=fake_walk):
                result = nr.scan_root(root)
            self.assertEqual(result["status"], "INCOMPLETE")
            self.assertTrue(result["scan_errors"])

    def test_apk_inspection_reads_native_abis_and_manifest_values(self):
        with tempfile.TemporaryDirectory() as tmp:
            apk = Path(tmp) / "app.apk"
            with zipfile.ZipFile(apk, "w") as zf:
                zf.writestr("lib/arm64-v8a/libnative.so", b"fake-native-binary")
                zf.writestr("AndroidManifest.xml", b"placeholder")
            def fake_command(args, cwd=None, timeout=60):
                key = args[1:3]
                values = {
                    ("manifest", "application-id"): nr.APP_ID,
                    ("manifest", "min-sdk"): "26",
                    ("manifest", "target-sdk"): "35",
                    ("manifest", "version-code"): "2",
                    ("manifest", "version-name"): "0.2.0",
                }
                value = values.get(tuple(key), "")
                return {"command": args, "cwd": None, "returncode": 0, "stdout": value + "\n",
                        "stderr": "", "timed_out": False, "duration_seconds": 0.01}
            with mock.patch.object(nr, "run_command", side_effect=fake_command):
                metadata, commands = nr.inspect_apk(apk, {"apkanalyzer": "apkanalyzer"})
            self.assertTrue(metadata["zip_container_valid"])
            self.assertEqual(metadata["abis"], ["arm64-v8a"])
            self.assertEqual(metadata["application_id"], nr.APP_ID)
            self.assertEqual(metadata["min_sdk"], 26)
            self.assertEqual(metadata["version_name"], "0.2.0")
            self.assertEqual(metadata["sha256"], nr.sha256_file(apk))
            self.assertEqual(len(commands), 5)

    def test_apk_with_corrupt_member_crc_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            apk = Path(tmp) / "corrupt.apk"
            with zipfile.ZipFile(apk, "w", compression=zipfile.ZIP_STORED) as zf:
                zf.writestr("assets/payload.bin", b"payload-data-for-crc-validation")
            with zipfile.ZipFile(apk) as zf:
                info = zf.getinfo("assets/payload.bin")
            data = bytearray(apk.read_bytes())
            data_offset = info.header_offset + 30 + len(info.filename.encode("utf-8")) + len(info.extra)
            data[data_offset] ^= 0x01
            apk.write_bytes(data)
            metadata, _ = nr.inspect_apk(apk, {})
            self.assertFalse(metadata["zip_container_valid"])
            self.assertIn("CRC mismatch", metadata["zip_container_error"])

    def test_zip_without_dependency_lockfile_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = self.make_project(Path(tmp) / "noryx_mobile")
            (project / "pubspec.lock").unlink()
            archive = Path(tmp) / "missing_lock.zip"
            with zipfile.ZipFile(archive, "w") as zf:
                for file in project.rglob("*"):
                    if file.is_file():
                        zf.write(file, file.relative_to(Path(tmp)))
            result = nr.inspect_zip(archive)
            self.assertFalse(result["valid_noryx_archive"])
            self.assertIn("pubspec.lock", result["reason"])

    def test_zip_member_paths_reject_parent_traversal(self):
        with self.assertRaisesRegex(ValueError, "traversal"):
            nr.normalize_rel("project/../../pubspec.yaml")

    def test_zip_member_paths_reject_drive_relative_paths(self):
        with self.assertRaisesRegex(ValueError, "drive-qualified"):
            nr.normalize_rel("C:relative\\pubspec.yaml")

    def test_zip_member_paths_reject_windows_alternate_streams_and_reserved_names(self):
        with self.assertRaisesRegex(ValueError, "Windows-invalid"):
            nr.normalize_rel("project/pubspec.yaml:payload")
        with self.assertRaisesRegex(ValueError, "reserved Windows device"):
            nr.normalize_rel("project/CON/lib.dart")

    def test_zip_archive_rejects_case_insensitive_path_collisions(self):
        with tempfile.TemporaryDirectory() as tmp:
            archive = Path(tmp) / "case_collision.zip"
            with zipfile.ZipFile(archive, "w") as zf:
                zf.writestr("noryx/pubspec.yaml", "name: first\n")
                zf.writestr("NORYX/PUBSPEC.YAML", "name: second\n")
            result = nr.inspect_zip(archive)
            self.assertFalse(result["valid_noryx_archive"])
            self.assertIn("Windows case-insensitive collisions", result["reason"])

    def test_zip_archive_rejects_symlink_members(self):
        import stat
        with tempfile.TemporaryDirectory() as tmp:
            archive = Path(tmp) / "symlink_member.zip"
            link = zipfile.ZipInfo("noryx/pubspec.yaml")
            link.create_system = 3
            link.external_attr = (stat.S_IFLNK | 0o777) << 16
            with zipfile.ZipFile(archive, "w") as zf:
                zf.writestr(link, "target.yaml")
            result = nr.inspect_zip(archive)
            self.assertFalse(result["valid_noryx_archive"])
            self.assertIn("symlink member", result["reason"])

    def test_zip_archive_rejects_file_used_as_parent_directory(self):
        with tempfile.TemporaryDirectory() as tmp:
            archive = Path(tmp) / "file_parent_conflict.zip"
            with zipfile.ZipFile(archive, "w") as zf:
                zf.writestr("noryx/android", "not a directory")
                zf.writestr("noryx/android/app/build.gradle.kts", 'applicationId = "com.noryx.mobile"')
            result = nr.inspect_zip(archive)
            self.assertFalse(result["valid_noryx_archive"])
            self.assertIn("used as a parent directory", result["reason"])

    def test_zip_mixed_project_roots_cannot_be_combined_into_false_match(self):
        with tempfile.TemporaryDirectory() as tmp:
            archive = Path(tmp) / "mixed_roots.zip"
            with zipfile.ZipFile(archive, "w") as zf:
                zf.writestr("project_a/pubspec.yaml", "name: noryx_mobile\n")
                zf.writestr("project_a/pubspec.lock", "packages: {}\n")
                zf.writestr("project_b/lib/main.dart", "void main() {}\n")
                zf.writestr("project_b/android/app/src/main/AndroidManifest.xml", "<manifest package='com.noryx.mobile'/>")
                zf.writestr("project_b/android/app/build.gradle.kts", 'android { defaultConfig { applicationId = "com.noryx.mobile" } }')
            result = nr.inspect_zip(archive)
            self.assertFalse(result["valid_noryx_archive"])
            self.assertIn("Project root is incomplete", result["reason"])

    def test_duplicate_normalized_zip_members_are_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            archive = Path(tmp) / "duplicate_members.zip"
            with zipfile.ZipFile(archive, "w") as zf:
                zf.writestr("noryx/pubspec.yaml", "name: first\n")
                zf.writestr("./noryx/pubspec.yaml", "name: second\n")
            result = nr.inspect_zip(archive)
            self.assertFalse(result["valid_noryx_archive"])
            self.assertIn("duplicate normalized member", result["reason"])

    def test_zip_entry_count_safety_limit_is_enforced(self):
        with tempfile.TemporaryDirectory() as tmp:
            archive = Path(tmp) / "many_entries.zip"
            with zipfile.ZipFile(archive, "w") as zf:
                zf.writestr("one.txt", "1")
                zf.writestr("two.txt", "2")
            result = nr.inspect_zip(archive, max_entries=1)
            self.assertFalse(result["valid_noryx_archive"])
            self.assertIn("safety limit", result["reason"])

    def test_scan_does_not_accept_unrelated_flutter_archive(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            project = self.make_project(root / "other_flutter", "com.example.app")
            archive = root / "other.zip"
            with zipfile.ZipFile(archive, "w") as zf:
                for file in project.rglob("*"):
                    if file.is_file():
                        zf.write(file, file.relative_to(root))
            result = nr.inspect_zip(archive)
            self.assertFalse(result["valid_noryx_archive"])


class DeviceParserTests(unittest.TestCase):
    def test_adb_devices_parser(self):
        output = """List of devices attached
R5CT1234567 device product:RE5 model:RMX device:RE5 transport_id:1
emulator-5554 offline
ABC unauthorized usb:1-1
"""
        parsed = nr.parse_adb_devices(output)
        self.assertEqual([x["state"] for x in parsed], ["device", "offline", "unauthorized"])
        self.assertEqual(parsed[0]["serial"], "R5CT1234567")

    def test_meminfo(self):
        self.assertEqual(nr.parse_mem_total_kib("MemTotal:        8192000 kB\n"), 8192000)
        self.assertIsNone(nr.parse_mem_total_kib("MemFree: 100 kB"))

    def test_data_filesystem_available(self):
        output = "Filesystem 1K-blocks Used Available Use% Mounted on\n/dev/block/dm-4 120000000 40000000 80000000 34% /data\n"
        self.assertEqual(nr.parse_data_available_bytes(output), 80000000 * 1024)
        self.assertEqual(nr.parse_data_storage_bytes(output), {
            "total_bytes": 120000000 * 1024,
            "used_bytes": 40000000 * 1024,
            "available_bytes": 80000000 * 1024,
        })

    def test_mem_available(self):
        self.assertEqual(nr.parse_mem_available_kib("MemAvailable: 2048000 kB\n"), 2048000)

    def test_battery_temperature_is_converted(self):
        parsed = nr.parse_battery("level: 84\nstatus: 2\ntemperature: 315\nvoltage: 4100\n")
        self.assertEqual(parsed["level"], 84)
        self.assertEqual(parsed["temperature_celsius"], 31.5)

    def test_aapt_badging(self):
        output = """package: name='com.noryx.mobile' versionCode='7' versionName='0.2.0'
sdkVersion:'26'
targetSdkVersion:'36'
native-code: 'arm64-v8a' 'armeabi-v7a'
"""
        parsed = nr.parse_aapt_badging(output)
        self.assertEqual(parsed["application_id"], nr.APP_ID)
        self.assertEqual(parsed["min_sdk"], 26)
        self.assertEqual(parsed["target_sdk"], 36)
        self.assertEqual(parsed["abis"], ["arm64-v8a", "armeabi-v7a"])


class DeviceCollectionTests(unittest.TestCase):
    def test_collect_device_records_real_probe_values(self):
        properties = {
            "ro.product.manufacturer": "realme",
            "ro.product.model": "RMX-TEST",
            "ro.product.device": "RE5",
            "ro.board.platform": "sm-test",
            "ro.hardware": "qcom",
            "ro.soc.manufacturer": "Qualcomm",
            "ro.soc.model": "Snapdragon Test",
            "ro.build.version.release": "15",
            "ro.build.version.sdk": "35",
            "ro.product.cpu.abi": "arm64-v8a",
            "ro.product.cpu.abilist": "arm64-v8a,armeabi-v7a",
            "ro.product.cpu.abilist32": "armeabi-v7a",
            "ro.product.cpu.abilist64": "arm64-v8a",
            "ro.hardware.egl": "adreno",
            "ro.opengles.version": "196610",
        }
        def fake_command(args, cwd=None, timeout=30):
            joined = " ".join(args)
            stdout = ""
            if args[1:] == ["devices", "-l"]:
                stdout = "List of devices attached\nREALME-123 device usb:1-2 product:RE5 model:RMX-TEST\n"
            elif args[1:] == ["-d", "get-serialno"]:
                stdout = "REALME-123\n"
            elif " getprop " in f" {joined} ":
                prop = args[-1]
                stdout = properties.get(prop, "") + "\n"
            elif "/proc/meminfo" in joined:
                stdout = "MemTotal: 8192000 kB\nMemAvailable: 2048000 kB\n"
            elif "df -k /data" in joined:
                stdout = "Filesystem 1K-blocks Used Available Use% Mounted on\n/dev/block/dm-4 120000000 40000000 80000000 34% /data\n"
            elif "dumpsys battery" in joined:
                stdout = "level: 82\nstatus: 2\ntemperature: 320\n"
            elif "dumpsys thermalservice" in joined:
                stdout = "Thermal Status: 0\n"
            elif "/proc/cpuinfo" in joined:
                stdout = "processor: 0\nHardware: Qualcomm SOC\nCPU implementer: 0x51\nprocessor: 1\n"
            elif "dumpsys SurfaceFlinger" in joined:
                stdout = "GLES: Qualcomm, Adreno (TM) GPU\n"
            return {"command": args, "cwd": None, "returncode": 0, "stdout": stdout,
                    "stderr": "", "timed_out": False, "duration_seconds": 0.01}
        with mock.patch.object(nr, "run_command", side_effect=fake_command):
            report = nr.collect_device("adb")
        self.assertTrue(report["ready"])
        self.assertTrue(report["physical_device"])
        self.assertTrue(report["usb_connected"])
        self.assertEqual(report["properties"]["manufacturer"], "realme")
        self.assertEqual(report["api_level_int"], 35)
        self.assertEqual(report["supported_abis"], ["arm64-v8a", "armeabi-v7a"])
        self.assertEqual(report["memory_total_gib"], 7.812)
        self.assertEqual(report["memory_available_gib"], 1.953)
        self.assertEqual(report["data_storage"]["available_bytes"], 80000000 * 1024)
        self.assertIn("Adreno", report["gpu"]["surfaceflinger_identification_lines"][0])
        self.assertEqual(report["battery"]["temperature_celsius"], 32.0)

    def test_multiple_devices_require_explicit_serial(self):
        fake = {"command": ["adb", "devices", "-l"], "cwd": None, "returncode": 0,
                "stdout": "List of devices attached\nA device\nB device\n", "stderr": "",
                "timed_out": False, "duration_seconds": 0.01}
        with mock.patch.object(nr, "run_command", return_value=fake):
            report = nr.collect_device("adb")
        self.assertFalse(report["ready"])
        self.assertIn("Multiple ADB devices", report["selection_error"])


class ResumedActivityTests(unittest.TestCase):
    def test_accepts_resumed_activity_record_for_target_package(self):
        output = "mResumedActivity: ActivityRecord{123 u0 com.noryx.mobile/.MainActivity t42}"
        self.assertTrue(nr.is_app_resumed_activity(output))

    def test_accepts_top_resumed_activity_record_for_target_package(self):
        output = "topResumedActivity=ActivityRecord{123 u0 com.noryx.mobile/.MainActivity t42}"
        self.assertTrue(nr.is_app_resumed_activity(output))

    def test_accepts_vendor_resumed_activity_record_for_target_package(self):
        output = "ResumedActivity: ActivityRecord{123 u0 com.noryx.mobile/.MainActivity t42}"
        self.assertTrue(nr.is_app_resumed_activity(output))

    def test_rejects_other_foreground_package(self):
        output = "mResumedActivity: ActivityRecord{123 u0 com.android.launcher/.Home t1}"
        self.assertFalse(nr.is_app_resumed_activity(output))

    def test_rejects_target_package_without_resumed_marker(self):
        output = "ActivityRecord{123 u0 com.noryx.mobile/.MainActivity t42}"
        self.assertFalse(nr.is_app_resumed_activity(output))

    def test_rejects_longer_package_with_target_as_prefix(self):
        output = "mResumedActivity: ActivityRecord{123 u0 com.noryx.mobile.preview/.MainActivity t42}"
        self.assertFalse(nr.is_app_resumed_activity(output))


class DeviceTransportTests(unittest.TestCase):
    def test_emulator_is_never_treated_as_physical_device(self):
        result = nr.assess_device_transport(
            "emulator-5554", "product:sdk_gphone model:sdk_gphone64_x86_64",
            {"hardware": "ranchu", "device": "generic", "model": "sdk_gphone64_x86_64", "is_qemu": "1"},
        )
        self.assertFalse(result["physical_device"])
        self.assertFalse(result["usb_connected"])

    def test_physical_usb_transport_is_required(self):
        result = nr.assess_device_transport(
            "R5CT123456", "usb:1-4 product:RE5 model:RMX-TEST",
            {"hardware": "qcom", "device": "RE5", "model": "RMX-TEST", "is_qemu": "0"},
        )
        self.assertTrue(result["physical_device"])
        self.assertTrue(result["usb_connected"])

    def test_adb_usb_selector_can_confirm_transport_when_long_listing_omits_it(self):
        result = nr.assess_device_transport(
            "R5CT123456", "product:RE5 model:RMX-TEST",
            {"hardware": "qcom", "device": "RE5", "model": "RMX-TEST", "is_qemu": "0"},
            usb_probe_serial="R5CT123456",
        )
        self.assertTrue(result["usb_connected"])

    def test_non_usb_transport_is_not_accepted(self):
        result = nr.assess_device_transport(
            "R5CT123456", "product:RE5 model:RMX-TEST",
            {"hardware": "qcom", "device": "RE5", "model": "RMX-TEST", "is_qemu": "0"},
        )
        self.assertTrue(result["physical_device"])
        self.assertFalse(result["usb_connected"])


class AndroidSdkDiscoveryTests(unittest.TestCase):
    def test_discovers_adb_and_sdk_tools_inside_sdk_root(self):
        with tempfile.TemporaryDirectory() as tmp:
            sdk = Path(tmp) / "Android" / "Sdk"
            paths = [
                sdk / "platform-tools" / "adb.exe",
                sdk / "cmdline-tools" / "latest" / "bin" / "apkanalyzer.bat",
                sdk / "build-tools" / "36.0.0" / "aapt.exe",
                sdk / "build-tools" / "36.0.0" / "apksigner.bat",
            ]
            for item in paths:
                item.parent.mkdir(parents=True, exist_ok=True)
                item.write_text("stub", encoding="utf-8")
            with mock.patch.object(nr.shutil, "which", return_value=None), \
                 mock.patch.dict(nr.os.environ, {"ANDROID_SDK_ROOT": str(sdk), "ANDROID_HOME": "", "LOCALAPPDATA": ""}, clear=False):
                discovered = nr.find_android_sdk_tools()
            self.assertEqual(discovered["adb"], str(paths[0]))
            self.assertEqual(discovered["apkanalyzer"], str(paths[1]))
            self.assertEqual(discovered["aapt"], str(paths[2]))
            self.assertEqual(discovered["apksigner"], str(paths[3]))

    def test_sdk_build_tools_are_sorted_numerically(self):
        with tempfile.TemporaryDirectory() as tmp:
            sdk = Path(tmp) / "Sdk"
            older = sdk / "build-tools" / "9.0.0" / "apksigner"
            newer = sdk / "build-tools" / "36.0.0" / "apksigner"
            for item in (older, newer):
                item.parent.mkdir(parents=True, exist_ok=True)
                item.write_text("stub", encoding="utf-8")
            with mock.patch.object(nr.shutil, "which", return_value=None), \
                 mock.patch.dict(nr.os.environ, {"ANDROID_SDK_ROOT": str(sdk), "ANDROID_HOME": "", "LOCALAPPDATA": ""}, clear=False):
                discovered = nr.find_android_sdk_tools()
            self.assertEqual(discovered["apksigner"], str(newer))

    def test_stable_sdk_release_beats_matching_rc_directory(self):
        with tempfile.TemporaryDirectory() as tmp:
            sdk = Path(tmp) / "Sdk"
            release = sdk / "build-tools" / "36.0.0" / "apksigner"
            release_candidate = sdk / "build-tools" / "36.0.0-rc1" / "apksigner"
            for item in (release_candidate, release):
                item.parent.mkdir(parents=True, exist_ok=True)
                item.write_text("stub", encoding="utf-8")
            with mock.patch.object(nr.shutil, "which", return_value=None), \
                 mock.patch.dict(nr.os.environ, {"ANDROID_SDK_ROOT": str(sdk), "ANDROID_HOME": "", "LOCALAPPDATA": ""}, clear=False):
                discovered = nr.find_android_sdk_tools()
            self.assertEqual(discovered["apksigner"], str(release))


class CommandRunnerTests(unittest.TestCase):
    def test_timeout_is_reported_without_claiming_success(self):
        import subprocess
        with mock.patch.object(nr.subprocess, "run", side_effect=subprocess.TimeoutExpired(["slow"], 1)):
            result = nr.run_command(["slow"], timeout=1)
        self.assertTrue(result["timed_out"])
        self.assertIsNone(result["returncode"])
        self.assertFalse(nr.command_ok(result))


class WindowsCommandRunnerTests(unittest.TestCase):
    def test_batch_wrappers_are_intentionally_invoked_through_shell(self):
        completed = subprocess.CompletedProcess(args=["tool.bat"], returncode=0, stdout="ok", stderr="")
        with mock.patch.object(nr, "os", SimpleNamespace(name="nt")), \
             mock.patch.object(nr.subprocess, "run", return_value=completed) as run:
            result = nr.run_command([r"C:\Android\Sdk\cmdline-tools\latest\bin\apkanalyzer.bat", "--help"])
        self.assertTrue(nr.command_ok(result))
        self.assertTrue(run.call_args.kwargs["shell"])

    def test_native_executables_remain_shell_false_on_windows(self):
        completed = subprocess.CompletedProcess(args=["adb.exe"], returncode=0, stdout="ok", stderr="")
        with mock.patch.object(nr, "os", SimpleNamespace(name="nt")), \
             mock.patch.object(nr.subprocess, "run", return_value=completed) as run:
            result = nr.run_command([r"C:\Android\Sdk\platform-tools\adb.exe", "version"])
        self.assertTrue(nr.command_ok(result))
        self.assertFalse(run.call_args.kwargs["shell"])


class SafetyTests(unittest.TestCase):
    def test_launch_without_install_is_rejected_without_touching_tools(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = Path(tmp)
            out = project / "evidence"
            with mock.patch.object(nr, "find_android_sdk_tools", side_effect=AssertionError("must not probe tools")):
                report = nr.run_acceptance(project, None, False, True, out, 10)
            self.assertEqual(report["gate_status"], "BLOCKED")
            self.assertTrue((out / "acceptance.json").is_file())
            self.assertIn("authorization_flags", [x["name"] for x in report["checks"]])

    def test_invalid_source_is_rejected_before_external_commands(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = Path(tmp)
            out = project / "evidence"
            with mock.patch.object(nr, "find_android_sdk_tools", side_effect=AssertionError("must not probe tools")):
                report = nr.run_acceptance(project, None, False, False, out, 10)
            self.assertEqual(report["gate_status"], "BLOCKED")
            self.assertEqual(report["checks"][0]["name"], "source_identity")
            self.assertEqual(report["checks"][0]["status"], "BLOCKED")


class AcceptanceFlowTests(unittest.TestCase):
    make_project = ProjectInspectionTests.make_project

    def _run_mocked_acceptance(self, project: Path, out: Path, install: bool, launch: bool, app_resumed: bool = True):
        tools = {
            "flutter": "flutter", "dart": "dart", "adb": "adb", "java": "java",
            "apkanalyzer": "apkanalyzer", "aapt": None, "apksigner": "apksigner",
        }
        device = {
            "ready": True,
            "physical_device": True,
            "usb_connected": True,
            "connection_details": "usb:1-2 product:RE5",
            "selected_serial": "REALME-TEST-DEVICE",
            "api_level_int": 35,
            "supported_abis": ["arm64-v8a", "armeabi-v7a"],
        }
        apk_metadata = {
            "exists": True,
            "application_id": nr.APP_ID,
            "min_sdk": 26,
            "target_sdk": 35,
            "version_code": 1,
            "version_name": "0.1.0",
            "abis": ["arm64-v8a"],
            "native_library_count": 2,
            "zip_container_valid": True,
        }
        def fake_command(args, cwd=None, timeout=60):
            args_text = " ".join(str(x) for x in args)
            stdout = "OK"
            if " install -r " in f" {args_text} ":
                stdout = "Success\n"
            elif " pm path " in f" {args_text} ":
                stdout = "package:/data/app/com.noryx.mobile/base.apk\n"
            elif " monkey " in f" {args_text} ":
                stdout = "Events injected: 1\n"
            elif " pidof " in f" {args_text} ":
                stdout = "12345\n"
            elif "dumpsys activity activities" in args_text:
                package_activity = "com.noryx.mobile/.MainActivity" if app_resumed else "com.android.launcher/.Home"
                stdout = f"mResumedActivity: ActivityRecord{{123 u0 {package_activity} t42}}\n"
            return {"command": args, "cwd": str(cwd) if cwd else None, "returncode": 0,
                    "stdout": stdout, "stderr": "", "timed_out": False, "duration_seconds": 0.01}
        with mock.patch.object(nr, "find_android_sdk_tools", return_value=tools), \
             mock.patch.object(nr, "collect_device", return_value=device), \
             mock.patch.object(nr, "inspect_apk", return_value=(apk_metadata, {})), \
             mock.patch.object(nr, "verify_apk_signature", return_value={"status": "PASS", "certificate_sha256": "a" * 64}), \
             mock.patch.object(nr, "run_command", side_effect=fake_command):
            return nr.run_acceptance(project, "REALME-TEST-DEVICE", install, launch, out, 10)

    def test_preflight_can_pass_without_closing_m0102_gate(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            project = self.make_project(base / "noryx")
            report = self._run_mocked_acceptance(project, base / "evidence", False, False)
            self.assertEqual(report["preinstall_status"], "PASS")
            self.assertEqual(report["gate_status"], "BLOCKED")
            self.assertTrue(any("M010.2 remains OPEN" in x for x in report["blockers"]))

    def test_pub_get_lockfile_mutation_is_rolled_back_and_blocks_build(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            project = self.make_project(base / "noryx")
            lockfile = project / "pubspec.lock"
            original = lockfile.read_bytes()
            tools = {"flutter": "flutter", "dart": None, "adb": None, "java": None,
                     "apkanalyzer": None, "aapt": None, "apksigner": None}
            def fake_command(args, cwd=None, timeout=60):
                if args[1:3] == ["pub", "get"]:
                    lockfile.write_text("packages:\n  new_dependency: {}\n", encoding="utf-8")
                return {"command": args, "cwd": str(cwd) if cwd else None, "returncode": 0,
                        "stdout": "OK\n", "stderr": "", "timed_out": False, "duration_seconds": 0.01}
            with mock.patch.object(nr, "find_android_sdk_tools", return_value=tools), \
                 mock.patch.object(nr, "run_command", side_effect=fake_command):
                report = nr.run_acceptance(project, None, False, False, base / "evidence", 10)
            self.assertEqual(lockfile.read_bytes(), original)
            statuses = {x["name"]: x["status"] for x in report["checks"]}
            self.assertEqual(statuses["flutter_pub_get"], "FAIL")
            self.assertEqual(statuses["pubspec_lock_integrity"], "FAIL")
            self.assertEqual(statuses["flutter_analyze"], "BLOCKED")
            self.assertTrue((base / "evidence" / "pubspec.lock.after-rejected-resolution").is_file())

    def test_full_gate_requires_install_and_resumed_launch_evidence(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            project = self.make_project(base / "noryx")
            report = self._run_mocked_acceptance(project, base / "evidence", True, True)
            self.assertEqual(report["preinstall_status"], "PASS")
            self.assertEqual(report["gate_status"], "PASS")
            statuses = {x["name"]: x["status"] for x in report["checks"]}
            self.assertEqual(statuses["adb_install"], "PASS")
            self.assertEqual(statuses["installed_package_verification"], "PASS")
            self.assertEqual(statuses["app_launch"], "PASS")

    def test_running_process_without_resumed_app_activity_does_not_close_gate(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            project = self.make_project(base / "noryx")
            report = self._run_mocked_acceptance(project, base / "evidence", True, True, app_resumed=False)
            self.assertEqual(report["preinstall_status"], "PASS")
            self.assertEqual(report["gate_status"], "BLOCKED")
            statuses = {x["name"]: x["status"] for x in report["checks"]}
            self.assertEqual(statuses["app_launch"], "FAIL")


if __name__ == "__main__":
    unittest.main(verbosity=2)
