#!/usr/bin/env python3
"""Fail-closed documentary audit for the NORYX M017 release bundle.

This tool verifies artifact presence, declared SHA-256 digests, ZIP integrity,
source archive shape, and evidence-log consistency. It does NOT authenticate
who produced the logs, decode Android APK certificates/manifests, or replace
human/device acceptance. A green result means READY_FOR_FINAL_HUMAN_REVIEW only.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import stat
import sys
import zipfile
from dataclasses import dataclass, asdict
from datetime import datetime, timezone
from pathlib import Path, PurePosixPath
from typing import Any

VERSION = "0.2.0"
APPLICATION_ID = "com.noryx.mobile"
REQUIRED_ARTIFACTS = {
    "flutter_source_zip",
    "debug_apk",
    "release_apk",
    "model_manifest",
    "license_notices",
    "release_notes",
}
REQUIRED_CHECKS = {
    "source_identity",
    "dependency_lock",
    "flutter_analyze",
    "flutter_tests",
    "debug_build",
    "release_build",
    "apk_package_id",
    "apk_sdk_abi",
    "apk_signature",
    "device_install",
    "foreground_launch",
    "offline_smoke",
    "permission_security_review",
    # Feature-level acceptance evidence. Generic smoke tests are insufficient
    # to certify the complete multi-milestone application.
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
HEX_SHA256 = re.compile(r"^[0-9a-f]{64}$")
MAX_MANIFEST_BYTES = 10 * 1024 * 1024
MAX_MODEL_MANIFEST_BYTES = 10 * 1024 * 1024
MAX_RELEASE_TEXT_BYTES = 5 * 1024 * 1024
MAX_EVIDENCE_LOG_BYTES = 16 * 1024 * 1024


@dataclass
class Finding:
    subject: str
    status: str
    detail: str


def read_bounded_file(path: Path, max_bytes: int) -> bytes | None:
    """Read a regular file only when it stays within a documented size cap."""
    try:
        if path.stat().st_size > max_bytes:
            return None
        with path.open("rb") as stream:
            data = stream.read(max_bytes + 1)
    except OSError:
        raise
    return data if len(data) <= max_bytes else None


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def safe_file(root: Path, relative: Any) -> tuple[Path | None, str | None]:
    if not isinstance(relative, str) or not relative.strip():
        return None, "path must be a non-empty relative string"
    # Manifests use POSIX relative paths on every host. Backslashes and drive
    # syntax are rejected instead of being reinterpreted differently on Windows.
    if "\\" in relative or relative.startswith("/") or re.match(r"^[A-Za-z]:", relative):
        return None, "absolute, drive-qualified, and backslash paths are forbidden"
    pure = PurePosixPath(relative)
    if any(part in {"", ".", ".."} for part in pure.parts):
        return None, "path traversal or empty path component is forbidden"
    candidate = root.joinpath(*pure.parts)
    try:
        root_real = root.resolve(strict=True)
        # Reject symlinks in every path component, even if they resolve inside root.
        current = root
        for part in pure.parts:
            current = current / part
            if current.is_symlink():
                return None, "symbolic links are forbidden in release evidence paths"
        resolved = candidate.resolve(strict=True)
        resolved.relative_to(root_real)
    except FileNotFoundError:
        return None, "file does not exist"
    except ValueError:
        return None, "resolved path escapes the release root"
    if not resolved.is_file():
        return None, "path is not a regular file"
    return resolved, None


def check_zip(path: Path) -> tuple[bool, str]:
    if not zipfile.is_zipfile(path):
        return False, "not a ZIP archive"
    try:
        with zipfile.ZipFile(path) as archive:
            infos = archive.infolist()
            if len(infos) > 100_000:
                return False, "ZIP contains more than 100,000 entries"
            if sum(max(0, entry.file_size) for entry in infos) > 2 * 1024 * 1024 * 1024:
                return False, "ZIP uncompressed size exceeds 2 GiB audit limit"

            seen: dict[str, bool] = {}
            file_members: set[str] = set()
            for entry in infos:
                name = entry.filename
                if not name or "\\" in name or name.startswith("/") or re.match(r"^[A-Za-z]:", name):
                    return False, f"ZIP contains an absolute, drive-qualified or non-POSIX path: {name!r}"
                parts = name.rstrip("/").split("/")
                if any(part in {"", ".", ".."} for part in parts):
                    return False, f"ZIP contains a traversal or empty path component: {name}"
                if stat.S_ISLNK(entry.external_attr >> 16):
                    return False, f"ZIP contains a symbolic link: {name}"
                normalized = "/".join(parts).casefold()
                if normalized in seen:
                    return False, f"ZIP contains a duplicate/case-colliding member: {name}"
                # A previously declared file cannot be an ancestor of this entry.
                for index in range(1, len(parts)):
                    ancestor = "/".join(parts[:index]).casefold()
                    if ancestor in file_members:
                        return False, f"ZIP file/directory hierarchy conflict at: {name}"
                is_directory = entry.is_dir()
                seen[normalized] = is_directory
                if not is_directory:
                    if any(existing.startswith(normalized + "/") for existing in seen):
                        return False, f"ZIP file/directory hierarchy conflict at: {name}"
                    file_members.add(normalized)

            bad = archive.testzip()
            if bad:
                return False, f"CRC failure in {bad}"
    except (OSError, zipfile.BadZipFile, RuntimeError) as exc:
        return False, f"ZIP integrity error: {type(exc).__name__}"
    return True, "ZIP path safety and CRC integrity passed"


def read_bounded_zip_text(archive: zipfile.ZipFile, member_name: str, max_bytes: int = 5 * 1024 * 1024) -> bytes | None:
    info = archive.getinfo(member_name)
    if info.file_size > max_bytes:
        return None
    with archive.open(info, "r") as stream:
        content = stream.read(max_bytes + 1)
    return content if len(content) <= max_bytes else None


def source_shape(path: Path) -> tuple[bool, str]:
    required_suffixes = {
        "pubspec.yaml",
        "pubspec.lock",
        "lib/main.dart",
        "android/app/src/main/AndroidManifest.xml",
    }
    try:
        with zipfile.ZipFile(path) as archive:
            infos = archive.infolist()
            names = [info.filename for info in infos if info.filename and not info.is_dir()]
            seen_names: set[str] = set()
            for info in infos:
                member_name = info.filename
                if not member_name or "\\" in member_name or member_name.startswith("/") or re.match(r"^[A-Za-z]:", member_name):
                    return False, f"source ZIP contains an absolute, drive-qualified or non-POSIX member path: {member_name!r}"
                raw_parts = member_name.rstrip("/").split("/")
                if any(part in {"", ".", ".."} for part in raw_parts):
                    return False, f"source ZIP contains a traversal or empty path component: {member_name}"
                if stat.S_ISLNK(info.external_attr >> 16):
                    return False, f"source ZIP contains a symbolic link: {member_name}"
                if any(re.search(r"[<>:\"|?*]", part) or part.endswith((".", " ")) for part in raw_parts):
                    return False, f"source ZIP contains a Windows-invalid path component: {member_name}"
                for part in raw_parts:
                    if re.fullmatch(r"(?i)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\..*)?", part):
                        return False, f"source ZIP contains a reserved Windows path component: {member_name}"
                normalized_member = "/".join(raw_parts).casefold()
                if normalized_member in seen_names:
                    return False, f"source ZIP contains a normalized/case-insensitive duplicate: {member_name}"
                seen_names.add(normalized_member)
            normalized_paths = [PurePosixPath(n) for n in names]
            forbidden_components = {".git", ".dart_tool", "build", ".gradle"}
            for member in normalized_paths:
                parts_lower = {part.lower() for part in member.parts}
                if parts_lower & forbidden_components:
                    return False, f"source ZIP contains generated or VCS directory: {member}"
                lower_name = member.name.lower()
                if lower_name.endswith((".jks", ".keystore", ".p12", ".pfx", ".pem")) or lower_name == "key.properties":
                    return False, f"source ZIP contains a signing/private-key file: {member}"
                if lower_name.startswith(".env") and lower_name not in {".env.example", ".env.template"}:
                    return False, f"source ZIP contains a potentially secret environment file: {member}"
            roots = {member.parts[0] for member in normalized_paths if member.parts}
            if len(roots) != 1:
                return False, "source ZIP must contain exactly one top-level project directory"
            root = next(iter(roots))
            normalized = {str(PurePosixPath(n)) for n in names}
            missing = sorted(f"{root}/{suffix}" for suffix in required_suffixes if f"{root}/{suffix}" not in normalized)
            if missing:
                return False, "source ZIP missing required Flutter/Android files: " + ", ".join(missing)
            gradle_candidates = [
                f"{root}/android/app/build.gradle",
                f"{root}/android/app/build.gradle.kts",
            ]
            gradle_name = next((n for n in gradle_candidates if n in normalized), None)
            if not gradle_name:
                return False, "source ZIP missing android/app/build.gradle(.kts)"
            gradle_bytes = read_bounded_zip_text(archive, gradle_name)
            manifest_bytes = read_bounded_zip_text(archive, f"{root}/android/app/src/main/AndroidManifest.xml")
            if gradle_bytes is None or manifest_bytes is None:
                return False, "Gradle/manifest text file exceeds the 5 MiB source-audit bound"
            gradle = gradle_bytes.decode("utf-8", errors="replace")
            manifest = manifest_bytes.decode("utf-8", errors="replace")
            # Ignore commented Gradle lines; the recovery utility independently
            # performs a stricter parse in M010.2.
            gradle_without_block_comments = re.sub(r"/\*.*?\*/", "", gradle, flags=re.DOTALL)
            active_gradle_lines = "\n".join(line.split("//", 1)[0] for line in gradle_without_block_comments.splitlines())
            app_id_match = re.search(r"\bapplicationId\s*(?:=\s*)?[\"']([^\"']+)[\"']", active_gradle_lines)
            if not app_id_match or app_id_match.group(1) != APPLICATION_ID:
                return False, "active Gradle applicationId is not exactly com.noryx.mobile"
            if "package=\"com.noryx.mobile\"" not in manifest and "package='com.noryx.mobile'" not in manifest:
                # Modern AGP may omit package from manifest; applicationId remains
                # authoritative. Namespace is deliberately not substituted.
                pass
            secret_patterns = [
                re.compile(rb"AIza[0-9A-Za-z_-]{30,}"),
                re.compile(rb"AKIA[0-9A-Z]{16}"),
                re.compile(rb"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----"),
            ]
            text_suffixes = {
                ".dart", ".kt", ".kts", ".java", ".xml", ".gradle",
                ".properties", ".yaml", ".yml", ".json", ".md", ".txt",
                ".toml", ".sh", ".ps1",
            }
            for member_name in names:
                if PurePosixPath(member_name).suffix.lower() not in text_suffixes:
                    continue
                raw = read_bounded_zip_text(archive, member_name)
                if raw is None:
                    return False, f"source text member exceeds the 5 MiB audit bound: {member_name}"
                if any(pattern.search(raw) for pattern in secret_patterns):
                    return False, f"source ZIP appears to contain a credential or private key in {member_name}"
    except (OSError, zipfile.BadZipFile, UnicodeError) as exc:
        return False, f"source ZIP inspection failed: {type(exc).__name__}"
    return True, "single-root Flutter source shape and exact active applicationId found"


def validate_model_manifest(path: Path) -> tuple[bool, str]:
    try:
        raw = read_bounded_file(path, MAX_MODEL_MANIFEST_BYTES)
        if raw is None:
            return False, "model manifest exceeds the 10 MiB audit bound"
        data = json.loads(raw.decode("utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        return False, f"model manifest is not valid UTF-8 JSON: {type(exc).__name__}"
    if not isinstance(data, dict) or type(data.get("schema_version")) is not int or data.get("schema_version") != 1 or not isinstance(data.get("models"), list):
        return False, "model manifest must contain integer schema_version=1 and a models array"
    seen_ids: set[str] = set()
    seen_file_names: set[str] = set()
    for index, item in enumerate(data["models"]):
        if not isinstance(item, dict):
            return False, f"model entry {index} must be an object"
        required = ("model_id", "version", "file_name", "sha256", "license", "source")
        if any(not isinstance(item.get(key), str) or not item[key].strip() for key in required):
            return False, f"model entry {index} is missing model_id/version/file_name/sha256/license/source"
        model_id = item["model_id"]
        if model_id in seen_ids:
            return False, f"duplicate model_id in manifest: {model_id}"
        seen_ids.add(model_id)
        if not HEX_SHA256.fullmatch(item["sha256"]):
            return False, f"model entry {index} has an invalid SHA-256"
        file_name = item["file_name"]
        if "\\" in file_name or "/" in file_name or file_name in {".", ".."}:
            return False, f"model entry {index} file_name must be a basename, not a local path"
        if re.search(r"[\x00-\x1f<>:\"|?*]", file_name) or file_name.endswith((".", " ")):
            return False, f"model entry {index} file_name contains Windows-invalid characters"
        if re.fullmatch(r"(?i)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\..*)?", file_name):
            return False, f"model entry {index} file_name uses a reserved Windows device name"
        normalized_file_name = file_name.casefold()
        if normalized_file_name in seen_file_names:
            return False, f"duplicate/case-colliding model file_name: {file_name}"
        seen_file_names.add(normalized_file_name)
        if "size_bytes" in item and (not isinstance(item["size_bytes"], int) or isinstance(item["size_bytes"], bool) or item["size_bytes"] <= 0):
            return False, f"model entry {index} size_bytes must be a positive integer when present"
    return True, f"model manifest schema valid ({len(data['models'])} model entries)"


def parse_utc(value: Any) -> bool:
    if not isinstance(value, str) or not value:
        return False
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return False
    return parsed.tzinfo is not None and parsed.utcoffset() == timezone.utc.utcoffset(parsed)


def audit(manifest_path: Path, root: Path) -> dict[str, Any]:
    findings: list[Finding] = []
    root = root.resolve(strict=True)
    manifest_candidate = manifest_path if manifest_path.is_absolute() else root / manifest_path
    try:
        manifest_relative = manifest_candidate.absolute().relative_to(root).as_posix()
    except ValueError as exc:
        raise ValueError("manifest must be located inside the release root") from exc
    manifest_file, manifest_path_error = safe_file(root, manifest_relative)
    if manifest_path_error or manifest_file is None:
        raise ValueError(f"cannot read manifest: {manifest_path_error or 'invalid path'}")
    try:
        raw_manifest = read_bounded_file(manifest_file, MAX_MANIFEST_BYTES)
        if raw_manifest is None:
            raise ValueError("manifest exceeds the 10 MiB audit bound")
        manifest = json.loads(raw_manifest.decode("utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot read manifest: {type(exc).__name__}") from exc
    if not isinstance(manifest, dict) or type(manifest.get("schema_version")) is not int or manifest.get("schema_version") != 1:
        raise ValueError("manifest schema_version must be integer 1")
    if manifest.get("application_id") != APPLICATION_ID:
        raise ValueError("manifest application_id must be exactly com.noryx.mobile")
    version = manifest.get("release_version")
    if not isinstance(version, str) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:\+[0-9]+)?", version):
        raise ValueError("release_version must use semantic version syntax, optionally with +build")
    audit_time_value = manifest.get("audit_created_at_utc")
    if not parse_utc(audit_time_value):
        raise ValueError("audit_created_at_utc must be an offset-aware UTC timestamp")
    audit_time = datetime.fromisoformat(audit_time_value.replace("Z", "+00:00"))

    artifacts = manifest.get("artifacts")
    if not isinstance(artifacts, list):
        raise ValueError("artifacts must be an array")
    by_role: dict[str, dict[str, Any]] = {}
    for item in artifacts:
        if not isinstance(item, dict) or not isinstance(item.get("role"), str):
            findings.append(Finding("artifact", "FAIL", "artifact entry must contain a role"))
            continue
        role = item["role"]
        if role in by_role:
            findings.append(Finding(f"artifact:{role}", "FAIL", "duplicate artifact role"))
        else:
            by_role[role] = item
    used_manifest_paths: set[str] = set()
    for role, item in by_role.items():
        item_path = item.get("path")
        if isinstance(item_path, str):
            normalized_path = item_path.replace("\\", "/").casefold()
            if normalized_path in used_manifest_paths:
                findings.append(Finding(f"artifact:{role}", "FAIL", "artifact path is reused or case-collides with another role"))
            used_manifest_paths.add(normalized_path)

    for role in sorted(REQUIRED_ARTIFACTS):
        item = by_role.get(role)
        if item is None:
            findings.append(Finding(f"artifact:{role}", "FAIL", "required release artifact is missing"))
            continue
        path, error = safe_file(root, item.get("path"))
        if error or path is None:
            findings.append(Finding(f"artifact:{role}", "FAIL", error or "invalid path"))
            continue
        declared = item.get("sha256")
        if not isinstance(declared, str) or not HEX_SHA256.fullmatch(declared):
            findings.append(Finding(f"artifact:{role}", "FAIL", "declared SHA-256 must be 64 lowercase hexadecimal characters"))
            continue
        actual = sha256_file(path)
        if actual != declared:
            findings.append(Finding(f"artifact:{role}", "FAIL", "SHA-256 mismatch"))
            continue
        if path.stat().st_size <= 0:
            findings.append(Finding(f"artifact:{role}", "FAIL", "release artifact is empty"))
            continue
        if role in {"flutter_source_zip", "debug_apk", "release_apk"}:
            ok, detail = check_zip(path)
            if not ok:
                findings.append(Finding(f"artifact:{role}", "FAIL", detail))
                continue
        if role == "flutter_source_zip":
            ok, detail = source_shape(path)
            findings.append(Finding(f"artifact:{role}", "PASS" if ok else "FAIL", detail))
        elif role == "model_manifest":
            ok, detail = validate_model_manifest(path)
            findings.append(Finding(f"artifact:{role}", "PASS" if ok else "FAIL", detail))
        elif role in {"license_notices", "release_notes"}:
            try:
                content_bytes = read_bounded_file(path, MAX_RELEASE_TEXT_BYTES)
                if content_bytes is None:
                    raise ValueError("text artifact exceeds the 5 MiB audit bound")
                content = content_bytes.decode("utf-8")
            except (OSError, UnicodeError, ValueError):
                findings.append(Finding(f"artifact:{role}", "FAIL", "artifact must be bounded, readable UTF-8 text"))
            else:
                nonempty = bool(content.strip())
                findings.append(Finding(f"artifact:{role}", "PASS" if nonempty else "FAIL", "non-empty UTF-8 text" if nonempty else "artifact contains no usable text"))
        else:
            findings.append(Finding(f"artifact:{role}", "PASS", f"present, SHA-256 verified ({path.stat().st_size} bytes)"))

    debug_item = by_role.get("debug_apk")
    release_item = by_role.get("release_apk")
    if debug_item and release_item and debug_item.get("sha256") == release_item.get("sha256"):
        findings.append(Finding("artifact:debug_apk/release_apk", "FAIL", "debug and release APK artifacts must not be byte-identical"))

    evidence = manifest.get("evidence")
    if not isinstance(evidence, list):
        raise ValueError("evidence must be an array")
    evidence_by_check: dict[str, dict[str, Any]] = {}
    for item in evidence:
        if not isinstance(item, dict) or not isinstance(item.get("check"), str):
            findings.append(Finding("evidence", "FAIL", "evidence entry must contain a check name"))
            continue
        check = item["check"]
        if check in evidence_by_check:
            findings.append(Finding(f"evidence:{check}", "FAIL", "duplicate evidence check"))
        else:
            evidence_by_check[check] = item
    for check in sorted(REQUIRED_CHECKS):
        item = evidence_by_check.get(check)
        if item is None:
            findings.append(Finding(f"evidence:{check}", "FAIL", "required acceptance evidence is missing"))
            continue
        exit_code = item.get("exit_code")
        if item.get("status") != "PASS" or not isinstance(exit_code, int) or isinstance(exit_code, bool) or exit_code != 0:
            findings.append(Finding(f"evidence:{check}", "FAIL", "evidence status must be PASS and exit_code must be the integer 0"))
            continue
        if item.get("application_id") != APPLICATION_ID:
            findings.append(Finding(f"evidence:{check}", "FAIL", "evidence does not identify the exact application ID"))
            continue
        if not parse_utc(item.get("captured_at_utc")):
            findings.append(Finding(f"evidence:{check}", "FAIL", "captured_at_utc must be an offset-aware UTC timestamp"))
            continue
        captured_at = datetime.fromisoformat(item["captured_at_utc"].replace("Z", "+00:00"))
        evidence_age = audit_time - captured_at
        if evidence_age.total_seconds() < 0 or evidence_age.total_seconds() > 7 * 24 * 60 * 60:
            findings.append(Finding(f"evidence:{check}", "FAIL", "evidence must be no more than seven days old and cannot be from the future relative to the audit timestamp"))
            continue
        command = item.get("command")
        if not isinstance(command, str) or not command.strip():
            findings.append(Finding(f"evidence:{check}", "FAIL", "evidence command is missing"))
            continue
        evidence_relative = item.get("path")
        if isinstance(evidence_relative, str):
            normalized_evidence_path = evidence_relative.replace("\\", "/").casefold()
            if normalized_evidence_path in used_manifest_paths:
                findings.append(Finding(f"evidence:{check}", "FAIL", "evidence path is reused or case-collides with another artifact/evidence path"))
                continue
            used_manifest_paths.add(normalized_evidence_path)
        path, error = safe_file(root, evidence_relative)
        if error or path is None:
            findings.append(Finding(f"evidence:{check}", "FAIL", error or "invalid path"))
            continue
        declared = item.get("sha256")
        if not isinstance(declared, str) or not HEX_SHA256.fullmatch(declared) or sha256_file(path) != declared:
            findings.append(Finding(f"evidence:{check}", "FAIL", "evidence log SHA-256 mismatch or malformed"))
            continue
        try:
            log_bytes = read_bounded_file(path, MAX_EVIDENCE_LOG_BYTES)
            if log_bytes is None:
                raise ValueError("evidence log exceeds the 16 MiB audit bound")
            log_text = log_bytes.decode("utf-8")
        except (OSError, UnicodeError, ValueError):
            findings.append(Finding(f"evidence:{check}", "FAIL", "evidence log must be bounded, readable UTF-8 text"))
            continue
        marker = f"NORYX_CHECK: {check} PASS"
        if marker not in log_text:
            findings.append(Finding(f"evidence:{check}", "FAIL", f"evidence log does not contain exact marker: {marker}"))
            continue
        findings.append(Finding(f"evidence:{check}", "PASS", "timestamped command record and hashed PASS log are internally consistent"))

    unknown_checks = sorted(set(evidence_by_check) - REQUIRED_CHECKS)
    for check in unknown_checks:
        findings.append(Finding(f"evidence:{check}", "WARN", "unrecognized extra check; not used for release readiness"))

    failures = sum(x.status == "FAIL" for x in findings)
    warnings = sum(x.status == "WARN" for x in findings)
    return {
        "schema_version": 1,
        "tool": "noryx_release_gate",
        "tool_version": VERSION,
        "application_id": APPLICATION_ID,
        "release_version": version,
        "decision": "BLOCKED" if failures else "READY_FOR_FINAL_HUMAN_REVIEW",
        "automatically_certifies_application_complete": False,
        "limitations": [
            "This audit does not authenticate evidence producers or device identity.",
            "APK ZIP CRC checks do not decode Android manifests or verify signing certificates.",
            "Device and security records still require human review against original command output.",
            "A passing audit is not a substitute for M010.2 or physical-device acceptance.",
        ],
        "summary": {"checks": len(findings), "passed": sum(x.status == "PASS" for x in findings), "failed": failures, "warnings": warnings},
        "findings": [asdict(x) for x in findings],
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", action="version", version=f"noryx_release_gate {VERSION}")
    sub = parser.add_subparsers(dest="command", required=True)
    cmd = sub.add_parser("audit", help="audit an M017 release manifest")
    cmd.add_argument("--root", required=True, type=Path, help="release staging directory")
    cmd.add_argument("--manifest", required=True, type=Path, help="manifest JSON (relative paths resolve from --root)")
    cmd.add_argument("--out", required=True, type=Path, help="write JSON result")
    args = parser.parse_args(argv)
    try:
        report = audit(args.manifest if args.manifest.is_absolute() else args.root / args.manifest, args.root)
    except (OSError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    output_path = args.out if args.out.is_absolute() else args.root / args.out
    output_path.parent.mkdir(parents=True, exist_ok=True)
    tmp = output_path.with_name(output_path.name + ".tmp")
    tmp.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    tmp.replace(output_path)
    print(f"M017 release evidence audit: {report['decision']}")
    print(f"PASS={report['summary']['passed']} FAIL={report['summary']['failed']} WARN={report['summary']['warnings']}")
    print(f"Report: {output_path}")
    return 0 if report["decision"] == "READY_FOR_FINAL_HUMAN_REVIEW" else 2


if __name__ == "__main__":
    raise SystemExit(main())
