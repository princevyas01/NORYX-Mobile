#!/usr/bin/env python3
"""Verified APK inspection and cautious physical-device acceptance for NORYX.

The module deliberately defaults to read-only device discovery. Installation and
launch are separate explicit flags. It never invokes calls, messages, email,
settings mutations, permission grants, or stress tests.
"""
from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time
import zipfile
from dataclasses import dataclass
from typing import Callable, Sequence

PACKAGE_ID = "com.noryx.mobile"
EXPECTED_MIN_SDK = 26
EXPECTED_TARGET_SDK = 35
DEFAULT_BUILD_TOOLS = "36.0.0"


@dataclass(frozen=True)
class CommandResult:
    returncode: int
    stdout: str
    stderr: str = ""


Runner = Callable[[Sequence[str]], CommandResult]


def run_command(args: Sequence[str]) -> CommandResult:
    """Run a native command, correctly routing Windows batch files through cmd."""
    if not args:
        raise ValueError("command argument vector must not be empty")
    command = [str(value) for value in args]
    if os.name == "nt" and Path(command[0]).suffix.casefold() in {".bat", ".cmd"}:
        command_line = subprocess.list2cmdline(command)
        command = [os.environ.get("COMSPEC", "cmd.exe"), "/d", "/s", "/c", command_line]
    timeout_seconds = 180
    try:
        completed = subprocess.run(
            command,
            check=False,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout_seconds,
        )
    except subprocess.TimeoutExpired as exc:
        # Never echo the full argv here: ADB serials and future credential-bearing
        # arguments must not leak into terminal output or copied diagnostics.
        executable = Path(command[0]).name
        raise RuntimeError(
            f"{executable} exceeded the {timeout_seconds}-second command timeout; no success is assumed."
        ) from None
    return CommandResult(completed.returncode, completed.stdout, completed.stderr)


def _combined(result: CommandResult) -> str:
    return "\n".join(part for part in (result.stdout, result.stderr) if part).strip()


def _require_success(label: str, result: CommandResult) -> str:
    output = _combined(result)
    if result.returncode != 0:
        raise RuntimeError(f"{label} failed (exit {result.returncode}): {output[:4000]}")
    return output


def parse_aapt_badging(output: str) -> dict[str, str | list[str]]:
    """Parse package and SDK metadata from `aapt dump badging` output."""
    package_match = re.search(r"(?m)^package:\s+name='([^']+)'(?:\s+versionCode='([^']*)')?(?:\s+versionName='([^']*)')?", output)
    min_match = re.search(r"(?m)^sdkVersion:'(\d+)'\s*$", output)
    target_match = re.search(r"(?m)^targetSdkVersion:'(\d+)'\s*$", output)
    if not package_match:
        raise ValueError("aapt output does not contain a valid package: line")
    if not min_match or not target_match:
        raise ValueError("aapt output is missing sdkVersion or targetSdkVersion")
    native_line = re.search(r"(?m)^native-code:\s*(.*)$", output)
    native = re.findall(r"'([^']+)'", native_line.group(1)) if native_line else []
    return {
        "package": package_match.group(1),
        "version_code": package_match.group(2) or "",
        "version_name": package_match.group(3) or "",
        "min_sdk": min_match.group(1),
        "target_sdk": target_match.group(1),
        "native_code": native,
    }


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def find_android_tools(sdk_root: Path, build_tools: str = DEFAULT_BUILD_TOOLS) -> dict[str, Path]:
    directory = sdk_root / "build-tools" / build_tools
    suffix = ".exe" if os.name == "nt" else ""
    tools = {
        "aapt": directory / f"aapt{suffix}",
        "apksigner": directory / ("apksigner.bat" if os.name == "nt" else "apksigner"),
        "zipalign": directory / f"zipalign{suffix}",
    }
    missing = [f"{name}: {path}" for name, path in tools.items() if not path.is_file()]
    if missing:
        raise FileNotFoundError("Android Build-Tools are incomplete:\n" + "\n".join(missing))
    return tools


def verify_apk(
    apk_path: Path,
    sdk_root: Path,
    *,
    build_tools: str = DEFAULT_BUILD_TOOLS,
    expected_package: str = PACKAGE_ID,
    expected_min_sdk: int = EXPECTED_MIN_SDK,
    expected_target_sdk: int = EXPECTED_TARGET_SDK,
    runner: Runner = run_command,
) -> dict[str, object]:
    """Verify APK archive, identity, SDK levels, signature and zip alignment."""
    apk_path = apk_path.expanduser().resolve()
    if not apk_path.is_file():
        raise FileNotFoundError(f"APK not found: {apk_path}")
    size = apk_path.stat().st_size
    if size < 64 * 1024:
        raise ValueError(f"APK is implausibly small ({size} bytes)")
    with zipfile.ZipFile(apk_path) as archive:
        bad_member = archive.testzip()
        if bad_member:
            raise ValueError(f"APK ZIP CRC failure at {bad_member}")
        names = set(archive.namelist())
        if "AndroidManifest.xml" not in names:
            raise ValueError("APK has no AndroidManifest.xml")
        if not any(name.startswith("classes") and name.endswith(".dex") for name in names):
            raise ValueError("APK has no DEX bytecode")

    tools = find_android_tools(sdk_root, build_tools)
    badging = _require_success(
        "aapt dump badging",
        runner([str(tools["aapt"]), "dump", "badging", str(apk_path)]),
    )
    metadata = parse_aapt_badging(badging)
    if metadata["package"] != expected_package:
        raise ValueError(f"APK package mismatch: expected {expected_package}, got {metadata['package']}")
    if int(str(metadata["min_sdk"])) != expected_min_sdk:
        raise ValueError(f"APK minSdk mismatch: expected {expected_min_sdk}, got {metadata['min_sdk']}")
    if int(str(metadata["target_sdk"])) != expected_target_sdk:
        raise ValueError(f"APK targetSdk mismatch: expected {expected_target_sdk}, got {metadata['target_sdk']}")

    signature_output = _require_success(
        "apksigner verify",
        runner([str(tools["apksigner"]), "verify", "--verbose", "--print-certs", str(apk_path)]),
    )
    alignment_output = _require_success(
        "zipalign check",
        runner([str(tools["zipalign"]), "-c", "-v", "4", str(apk_path)]),
    )
    return {
        **metadata,
        "apk": str(apk_path),
        "size_bytes": size,
        "sha256": sha256_file(apk_path),
        "signature_verified": True,
        "signature_summary": signature_output[:1200],
        "zipaligned": True,
        "zipalign_summary": alignment_output[:1200],
        "build_tools": build_tools,
    }


def validate_device_apk_compatibility(
    device: dict[str, str], metadata: dict[str, object]
) -> dict[str, object]:
    """Fail closed before install when Android API or native ABI compatibility is unknown/incompatible."""
    raw_api = str(device.get("api", "")).strip()
    if not raw_api.isdigit():
        raise RuntimeError("Device Android API level is unavailable; refusing APK installation without compatibility evidence.")
    device_api = int(raw_api)
    min_sdk = int(str(metadata.get("min_sdk", "0")))
    if min_sdk <= 0:
        raise RuntimeError("APK minSdk metadata is invalid; refusing installation.")
    if device_api < min_sdk:
        raise RuntimeError(
            f"Device API {device_api} is below APK minSdk {min_sdk}; refusing installation before ADB install."
        )

    apk_abis_value = metadata.get("native_code", [])
    if isinstance(apk_abis_value, str):
        apk_abis = {item for item in re.findall(r"[A-Za-z0-9_-]+", apk_abis_value) if item}
    elif isinstance(apk_abis_value, list):
        apk_abis = {str(item).strip() for item in apk_abis_value if str(item).strip()}
    else:
        raise RuntimeError("APK native ABI metadata has an unsupported format; refusing installation.")

    device_abis = {
        item.strip()
        for item in (device.get("abis", "") or device.get("abi", "")).split(",")
        if item.strip()
    }
    if apk_abis and not device_abis:
        raise RuntimeError("Device ABI list is unavailable for this native APK; refusing installation.")
    if apk_abis and not (apk_abis & device_abis):
        raise RuntimeError(
            "No compatible native ABI: APK supports " + ", ".join(sorted(apk_abis))
            + "; device reports " + ", ".join(sorted(device_abis))
            + ". Refusing installation before ADB install."
        )
    return {
        "device_api": device_api,
        "apk_min_sdk": min_sdk,
        "device_abis": sorted(device_abis),
        "apk_abis": sorted(apk_abis),
        "native_abi_check": "compatible" if apk_abis else "not-applicable-no-native-abi-metadata",
    }


def _parse_device_row(line: str) -> dict[str, str] | None:
    fields = line.strip().split()
    if len(fields) < 2 or fields[1] != "device":
        return None
    details: dict[str, str] = {}
    for field in fields[2:]:
        if ":" in field:
            key, value = field.split(":", 1)
            details[key] = value
    return {"serial": fields[0], "transport": details.get("usb", ""), "raw_state": fields[1]}


def parse_adb_devices(output: str) -> list[dict[str, str]]:
    devices: list[dict[str, str]] = []
    for line in output.splitlines():
        if line.strip().startswith("List of devices attached"):
            continue
        row = _parse_device_row(line)
        if row:
            devices.append(row)
    return devices


def select_usb_device(output: str, serial: str | None = None) -> dict[str, str]:
    devices = parse_adb_devices(output)
    if serial:
        devices = [item for item in devices if item["serial"] == serial]
    if not devices:
        raise RuntimeError("No authorized ADB device found. Unlock the phone, enable USB debugging and accept the RSA prompt.")
    if len(devices) != 1:
        raise RuntimeError("Multiple authorized ADB devices found. Disconnect extras or pass --serial with the exact device serial.")
    chosen = devices[0]
    if not chosen["transport"]:
        raise RuntimeError("Selected ADB device is not identified as USB. Network ADB and emulators are not accepted.")
    if chosen["serial"].startswith("emulator-"):
        raise RuntimeError("Emulators are not accepted for physical realme acceptance.")
    return chosen


def _adb(runner: Runner, serial: str, *args: str, optional: bool = False) -> str:
    result = runner(["adb", "-s", serial, *args])
    if result.returncode != 0:
        if optional:
            return f"[unavailable: {_combined(result)[:800]}]"
        raise RuntimeError(f"ADB command failed (exit {result.returncode}): adb -s <redacted> {' '.join(args)}: {_combined(result)[:2000]}")
    return result.stdout.strip()


def discover_realme_device(
    *, serial: str | None = None, runner: Runner = run_command
) -> dict[str, str]:
    listing = _require_success("adb devices -l", runner(["adb", "devices", "-l"]))
    selected = select_usb_device(listing, serial)
    props = {
        "manufacturer": _adb(runner, selected["serial"], "shell", "getprop", "ro.product.manufacturer"),
        "brand": _adb(runner, selected["serial"], "shell", "getprop", "ro.product.brand"),
        "model": _adb(runner, selected["serial"], "shell", "getprop", "ro.product.model"),
        "device": _adb(runner, selected["serial"], "shell", "getprop", "ro.product.device"),
        "android": _adb(runner, selected["serial"], "shell", "getprop", "ro.build.version.release"),
        "api": _adb(runner, selected["serial"], "shell", "getprop", "ro.build.version.sdk"),
        "abi": _adb(runner, selected["serial"], "shell", "getprop", "ro.product.cpu.abi"),
        "abis": _adb(runner, selected["serial"], "shell", "getprop", "ro.product.cpu.abilist"),
        "soc": _adb(runner, selected["serial"], "shell", "getprop", "ro.soc.model", optional=True),
        "board": _adb(runner, selected["serial"], "shell", "getprop", "ro.board.platform", optional=True),
        "qemu": _adb(runner, selected["serial"], "shell", "getprop", "ro.kernel.qemu", optional=True),
    }
    is_realme = (
        "realme" in props["manufacturer"].casefold()
        or "realme" in props["brand"].casefold()
        or props["model"].upper().startswith("RMX")
    )
    if not is_realme:
        raise RuntimeError(
            "Selected USB device is not verified as realme: "
            f"manufacturer={props['manufacturer']!r}, brand={props['brand']!r}, model={props['model']!r}"
        )
    if props["qemu"] == "1":
        raise RuntimeError("Selected Android target reports qemu=1; refusing emulator acceptance.")
    props["serial"] = selected["serial"]  # kept in memory only; never emitted to report
    return props


def _write_device_report(output_dir: Path, props: dict[str, str], raw: dict[str, str]) -> Path:
    output_dir.mkdir(parents=True, exist_ok=True)
    for filename, content in raw.items():
        (output_dir / filename).write_text(content + "\n", encoding="utf-8")
    serial = props.pop("serial", "")
    lines = [
        "# NORYX physical realme acceptance report",
        "",
        f"- Captured: {time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())}",
        f"- Package: `{PACKAGE_ID}`",
        "- ADB serial: intentionally omitted.",
        "- This report is a read-only discovery snapshot unless the operator separately passed `--install` or `--launch`.",
        "",
        "## Device identity",
        "",
        f"- Manufacturer: {props.get('manufacturer') or 'unknown'}",
        f"- Brand: {props.get('brand') or 'unknown'}",
        f"- Model: {props.get('model') or 'unknown'}",
        f"- Codename: {props.get('device') or 'unknown'}",
        f"- SoC: {props.get('soc') or 'not exposed'}",
        f"- Board: {props.get('board') or 'not exposed'}",
        f"- Android: {props.get('android') or 'unknown'} (API {props.get('api') or 'unknown'})",
        f"- ABI: {props.get('abi') or 'unknown'}",
        f"- ABI list: {props.get('abis') or 'unknown'}",
        "",
        "## Captured diagnostics",
        "",
    ]
    lines.extend(f"- `{name}`" for name in sorted(raw))
    lines += [
        "",
        "## Limits",
        "",
        "- Memory and storage readings are snapshots, not capacity guarantees.",
        "- GPU/accelerator hints do not establish usable model-runtime support.",
        "- No calls, messages, emails, settings changes, permissions grants or stress tests are performed.",
        "- Review device metadata before sharing this report.",
    ]
    report = output_dir / "DEVICE_ACCEPTANCE.md"
    report.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return report


def run_device_acceptance(
    *,
    output_dir: Path,
    launch: bool = False,
    serial: str | None = None,
    runner: Runner = run_command,
) -> Path:
    """Discover the connected realme; mutate only with explicit install/launch flags."""
    props = discover_realme_device(serial=serial, runner=runner)
    device_serial = props["serial"]
    raw: dict[str, str] = {}

    def capture(filename: str, *args: str, optional: bool = False) -> str:
        value = _adb(runner, device_serial, *args, optional=optional)
        raw[filename] = value
        return value

    capture("meminfo.txt", "shell", "cat", "/proc/meminfo")
    capture("storage.txt", "shell", "df", "-k", "/data")
    capture("battery.txt", "shell", "dumpsys", "battery", optional=True)
    capture("thermal.txt", "shell", "dumpsys", "thermalservice", optional=True)
    capture("cpu-online.txt", "shell", "cat", "/sys/devices/system/cpu/online", optional=True)
    capture("cpu-present.txt", "shell", "cat", "/sys/devices/system/cpu/present", optional=True)
    capture("features.txt", "shell", "pm", "list", "features", optional=True)
    gpu_properties = []
    for key in ("ro.opengles.version", "ro.hardware.egl", "ro.hardware.vulkan", "ro.gfx.driver.0", "ro.vendor.gpu"):
        value = _adb(runner, device_serial, "shell", "getprop", key, optional=True)
        gpu_properties.append(f"{key}={value}")
    raw["gpu-properties.txt"] = "\n".join(gpu_properties)

    if launch:
        package_path = _adb(runner, device_serial, "shell", "pm", "path", PACKAGE_ID)
        if not package_path.startswith("package:"):
            raise RuntimeError(f"{PACKAGE_ID} is not installed; use --install with a verified APK first.")
        raw["package-path.txt"] = package_path
        capture("launch.txt", "shell", "monkey", "-p", PACKAGE_ID, "1")
        capture("logcat.txt", "logcat", "-d", "-v", "time", "-s", "NORYX", "AndroidRuntime", "ActivityTaskManager", optional=True)

    return _write_device_report(output_dir, props, raw)


def _default_sdk_root() -> Path | None:
    value = os.environ.get("ANDROID_SDK_ROOT") or os.environ.get("ANDROID_HOME")
    if value:
        return Path(value)
    if os.name == "nt" and os.environ.get("LOCALAPPDATA"):
        return Path(os.environ["LOCALAPPDATA"]) / "Android" / "Sdk"
    return None


def main(argv: Sequence[str] | None = None, *, runner: Runner = run_command) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    apk_parser = sub.add_parser("verify-apk", help="Verify APK identity, SDK metadata, signature and zip alignment")
    apk_parser.add_argument("--apk", type=Path, required=True)
    apk_parser.add_argument("--sdk-root", type=Path, default=_default_sdk_root())
    apk_parser.add_argument("--build-tools", default=DEFAULT_BUILD_TOOLS)
    apk_parser.add_argument("--report", type=Path, default=Path("test-artifacts/APK_VERIFICATION.md"))
    device_parser = sub.add_parser("device", help="Read-only realme USB discovery; install/launch require explicit options")
    device_parser.add_argument("--serial", help="Exact ADB serial if more than one device is connected")
    device_parser.add_argument("--output-dir", type=Path, default=Path("test-artifacts/device"))
    device_parser.add_argument("--apk", type=Path, help="Debug APK for an explicitly requested install")
    device_parser.add_argument("--sdk-root", type=Path, default=_default_sdk_root())
    device_parser.add_argument("--build-tools", default=DEFAULT_BUILD_TOOLS)
    device_parser.add_argument("--install", action="store_true", help="Install the verified APK with adb install -r")
    device_parser.add_argument("--launch", action="store_true", help="Launch com.noryx.mobile after verifying installation")
    args = parser.parse_args(argv)

    try:
        if args.command == "verify-apk":
            if args.sdk_root is None:
                raise ValueError("Pass --sdk-root or set ANDROID_SDK_ROOT/ANDROID_HOME")
            result = verify_apk(args.apk, args.sdk_root, build_tools=args.build_tools, runner=runner)
            report_lines = [
                "# NORYX APK verification",
                "",
                f"- APK: `{result['apk']}`",
                f"- Package: `{result['package']}`",
                f"- Version: `{result['version_name']}` ({result['version_code']})",
                f"- minSdk: `{result['min_sdk']}`",
                f"- targetSdk: `{result['target_sdk']}`",
                f"- Size: `{result['size_bytes']}` bytes",
                f"- SHA-256: `{result['sha256']}`",
                f"- Signature verified: `{result['signature_verified']}`",
                f"- Zip aligned: `{result['zipaligned']}`",
                f"- Build Tools: `{result['build_tools']}`",
                "",
                "This verifies artifact metadata, signature and alignment; it does not verify application behavior.",
            ]
            args.report.parent.mkdir(parents=True, exist_ok=True)
            args.report.write_text("\n".join(report_lines) + "\n", encoding="utf-8")
            print(f"PASS: APK verified. SHA-256 {result['sha256']}")
            print(f"Report: {args.report}")
            return 0

        if args.install:
            if args.apk is None or args.sdk_root is None:
                raise ValueError("--install requires --apk and --sdk-root (or ANDROID_SDK_ROOT)")
            verified = verify_apk(args.apk, args.sdk_root, build_tools=args.build_tools, runner=runner)
            props = discover_realme_device(serial=args.serial, runner=runner)
            compatibility = validate_device_apk_compatibility(props, verified)
            serial_value = props["serial"]
            result = runner(["adb", "-s", serial_value, "install", "-r", str(args.apk.resolve())])
            _require_success("adb install", result)
            package_path = _adb(runner, serial_value, "shell", "pm", "path", PACKAGE_ID)
            if not package_path.startswith("package:"):
                raise RuntimeError("ADB install returned success but pm path cannot find com.noryx.mobile")
            report = run_device_acceptance(
                output_dir=args.output_dir,
                launch=args.launch,
                serial=args.serial,
                runner=runner,
            )
            print(f"PASS: verified APK installed on {props['manufacturer']} {props['model']}.")
            print(f"APK SHA-256: {verified['sha256']}")
            print(
                "Compatibility: "
                f"device API {compatibility['device_api']} >= minSdk {compatibility['apk_min_sdk']}; "
                f"ABI {compatibility['native_abi_check']}"
            )
            print(f"Device evidence: {report}")
            return 0

        report = run_device_acceptance(
            output_dir=args.output_dir,
            launch=args.launch,
            serial=args.serial,
            runner=runner,
        )
        print(f"PASS: read-only realme device report written to {report}")
        if args.launch:
            print("NORYX launch was requested; no install, calls, messages, emails or settings changes were made.")
        return 0
    except (OSError, ValueError, RuntimeError, zipfile.BadZipFile) as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
