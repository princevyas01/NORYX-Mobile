#!/usr/bin/env python3
"""Safely inspect and package a genuine NORYX Flutter source project.

Standard-library only. This tool never builds the application, installs APKs,
or declares release readiness. It refuses wrong package identities, incomplete
Flutter roots, symlinks, path collisions, and detected credential material.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
import zipfile
from dataclasses import asdict, dataclass
from datetime import datetime, timezone
from pathlib import Path, PurePosixPath
from typing import Iterable

TARGET_APPLICATION_ID = "com.noryx.mobile"
EXCLUDED_DIRS = {
    ".git", ".gradle", ".dart_tool", ".idea", ".vscode", ".kotlin",
    "build", "node_modules", "coverage", ".flutter-plugins",
}
EXCLUDED_NAMES = {
    "local.properties", "key.properties", "google-services.json",
    "service-account.json", "credentials.json",
}
EXCLUDED_SUFFIXES = {".jks", ".keystore", ".p12", ".pfx", ".pem"}
MAX_TEXT_SCAN_BYTES = 16 * 1024 * 1024
MAX_ARCHIVE_BYTES = 2 * 1024 * 1024 * 1024

SECRET_PATTERNS = [
    (re.compile(rb"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----"), "private-key material"),
    (re.compile(rb"AIza[0-9A-Za-z_-]{35}"), "Google API key"),
    (re.compile(rb"AKIA[0-9A-Z]{16}"), "AWS access-key identifier"),
    (re.compile(rb"(?i)(?:client_secret|api_secret|refresh_token)\s*[:=]\s*[\"'](?!YOUR_|REPLACE_|CHANGE_ME|<)[^\"']{8,}"), "credential assignment"),
    (re.compile(rb"(?i)-----BEGIN CERTIFICATE-----"), "embedded certificate bundle"),
]
APPLICATION_ID_RE = re.compile(
    r"(?m)^\s*applicationId\s*(?:=\s*)?[\"']([A-Za-z0-9_.]+)[\"']"
)
GRADLE_COMMENT_RE = re.compile(r"(?m)^\s*(?://|/\*|\*).*$")


@dataclass
class Finding:
    level: str
    code: str
    message: str
    path: str | None = None


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def safe_relative(path: Path, root: Path) -> str:
    relative = path.relative_to(root).as_posix()
    pure = PurePosixPath(relative)
    if pure.is_absolute() or any(part in ("", ".", "..") for part in pure.parts):
        raise ValueError(f"Unsafe source path: {relative}")
    if ":" in relative or "\x00" in relative:
        raise ValueError(f"Unsafe source path: {relative}")
    return relative


def candidate_gradle_files(android_dir: Path) -> list[Path]:
    candidates = [
        android_dir / "app" / "build.gradle.kts",
        android_dir / "app" / "build.gradle",
    ]
    return [item for item in candidates if item.is_file()]


def read_application_id(android_dir: Path) -> tuple[str | None, list[Finding]]:
    findings: list[Finding] = []
    found: list[tuple[str, Path]] = []
    for gradle_file in candidate_gradle_files(android_dir):
        try:
            text = gradle_file.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            findings.append(Finding("error", "GRADLE_ENCODING", "Gradle file is not UTF-8.", str(gradle_file)))
            continue
        text = GRADLE_COMMENT_RE.sub("", text)
        for match in APPLICATION_ID_RE.finditer(text):
            found.append((match.group(1), gradle_file))
    unique = {value for value, _ in found}
    if len(unique) == 0:
        findings.append(Finding("error", "APPLICATION_ID_MISSING", "No active applicationId was found in android/app Gradle files."))
        return None, findings
    if len(unique) > 1:
        findings.append(Finding("error", "APPLICATION_ID_AMBIGUOUS", f"Conflicting applicationIds found: {', '.join(sorted(unique))}."))
        return None, findings
    value = next(iter(unique))
    if value != TARGET_APPLICATION_ID:
        findings.append(Finding("error", "WRONG_APPLICATION_ID", f"Expected {TARGET_APPLICATION_ID}, found {value}."))
    return value, findings


def walk_source(root: Path) -> tuple[list[Path], list[Finding]]:
    files: list[Path] = []
    findings: list[Finding] = []
    for current, directories, filenames in os.walk(root, followlinks=False):
        current_path = Path(current)
        retained_dirs: list[str] = []
        for name in directories:
            item = current_path / name
            if name in EXCLUDED_DIRS:
                continue
            if item.is_symlink():
                findings.append(Finding("error", "SYMLINK_DIR", "Symlink directory is not allowed in a portable source bundle.", safe_relative(item, root)))
                continue
            retained_dirs.append(name)
        directories[:] = retained_dirs
        for name in filenames:
            item = current_path / name
            try:
                rel = safe_relative(item, root)
            except ValueError as error:
                findings.append(Finding("error", "UNSAFE_PATH", str(error)))
                continue
            if item.is_symlink():
                findings.append(Finding("error", "SYMLINK_FILE", "Symlink file is not allowed in a portable source bundle.", rel))
                continue
            if name in EXCLUDED_NAMES or item.suffix.lower() in EXCLUDED_SUFFIXES:
                findings.append(Finding("warning", "SECRET_FILE_EXCLUDED", "Sensitive/local configuration file was excluded. Recreate it locally from documented placeholders.", rel))
                continue
            if name.startswith(".env"):
                findings.append(Finding("warning", "ENV_FILE_EXCLUDED", "Environment file was excluded.", rel))
                continue
            if item.is_file():
                files.append(item)
    return sorted(files, key=lambda item: safe_relative(item, root).casefold()), findings


def inspect_project(source_root: Path) -> dict:
    root = source_root.expanduser().resolve()
    findings: list[Finding] = []
    required = [
        ("pubspec.yaml", "FLUTTER_MANIFEST"),
        ("pubspec.lock", "FLUTTER_LOCKFILE"),
        ("lib/main.dart", "FLUTTER_ENTRYPOINT"),
        ("android/app/src/main/AndroidManifest.xml", "ANDROID_MANIFEST"),
    ]
    for relative, code in required:
        if not (root / relative).is_file():
            findings.append(Finding("error", code, f"Required file is missing: {relative}", relative))

    if not root.is_dir():
        findings.append(Finding("error", "SOURCE_ROOT_MISSING", "Source root does not exist."))
        return {
            "schemaVersion": 1,
            "sourceRoot": str(root),
            "applicationId": None,
            "readyForPackaging": False,
            "findings": [asdict(item) for item in findings],
            "filesScanned": 0,
            "totalBytes": 0,
        }

    application_id, id_findings = read_application_id(root / "android") if (root / "android").is_dir() else (None, [
        Finding("error", "ANDROID_PROJECT_MISSING", "android/ directory is missing.")
    ])
    findings.extend(id_findings)

    files, walk_findings = walk_source(root)
    findings.extend(walk_findings)
    total_bytes = 0
    for item in files:
        try:
            total_bytes += item.stat().st_size
        except OSError as error:
            findings.append(Finding("error", "FILE_STAT_FAILED", str(error), safe_relative(item, root)))
            continue
        if item.stat().st_size > MAX_TEXT_SCAN_BYTES:
            continue
        try:
            sample = item.read_bytes()
        except OSError as error:
            findings.append(Finding("error", "FILE_READ_FAILED", str(error), safe_relative(item, root)))
            continue
        # Scan text-like inputs only; arbitrary binary assets are not decoded.
        if b"\x00" in sample[:8192]:
            continue
        for pattern, label in SECRET_PATTERNS:
            if pattern.search(sample):
                findings.append(Finding("error", "POSSIBLE_SECRET", f"Detected {label}; remove it and rotate the credential before packaging.", safe_relative(item, root)))
                break

    gradle_wrapper = (
        (root / "android/gradlew").is_file()
        or (root / "android/gradlew.bat").is_file()
    ) and (root / "android/gradle/wrapper/gradle-wrapper.jar").is_file()
    if not gradle_wrapper:
        findings.append(Finding("warning", "GRADLE_WRAPPER_INCOMPLETE", "Gradle wrapper script or JAR is missing; local Gradle may be required."))

    errors = [item for item in findings if item.level == "error"]
    return {
        "schemaVersion": 1,
        "sourceRoot": str(root),
        "applicationId": application_id,
        "readyForPackaging": not errors and application_id == TARGET_APPLICATION_ID,
        "filesScanned": len(files),
        "totalBytes": total_bytes,
        "gradleWrapperPresent": gradle_wrapper,
        "findings": [asdict(item) for item in findings],
    }


def package_project(source_root: Path, output_zip: Path) -> dict:
    root = source_root.expanduser().resolve()
    output_zip = output_zip.expanduser().resolve()
    report = inspect_project(root)
    if not report["readyForPackaging"]:
        raise RuntimeError("Source project is not eligible for packaging. Run inspect and fix all error findings.")

    files, findings = walk_source(root)
    output_zip.parent.mkdir(parents=True, exist_ok=True)
    if output_zip == root or root in output_zip.parents:
        raise RuntimeError("Output ZIP must be outside the source project root.")
    entries: list[dict] = []
    total = 0
    output_manifest_name = "SOURCE_MANIFEST.json"
    if output_zip.exists():
        output_zip.unlink()

    try:
        with zipfile.ZipFile(output_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6, allowZip64=True) as archive:
            for item in files:
                relative = safe_relative(item, root)
                size = item.stat().st_size
                total += size
                if total > MAX_ARCHIVE_BYTES:
                    raise RuntimeError("Source tree exceeds the 2 GiB packaging safety limit.")
                archive.write(item, f"NORYX_SOURCE/{relative}")
                entries.append({
                    "path": f"NORYX_SOURCE/{relative}",
                    "sizeBytes": size,
                    "sha256": sha256(item),
                })
            manifest = {
                "schemaVersion": 1,
                "project": "NORYX Mobile",
                "applicationId": TARGET_APPLICATION_ID,
                "createdAtUtc": datetime.now(timezone.utc).isoformat(),
                "sourceRootName": root.name,
                "fileCount": len(entries),
                "uncompressedBytes": total,
                "files": entries,
                "excludedSensitiveFiles": [
                    asdict(item) for item in findings if item.level == "warning"
                ],
                "releaseStatus": "SOURCE_BUNDLE_ONLY_NOT_A_BUILD_OR_RELEASE_ATTESTATION",
            }
            archive.writestr(
                f"NORYX_SOURCE/{output_manifest_name}",
                json.dumps(manifest, indent=2, sort_keys=True).encode("utf-8"),
            )
            checksum_lines = [
                f"{entry['sha256']}  {entry['path']}" for entry in entries
            ]
            archive.writestr(
                "NORYX_SOURCE/SHA256SUMS.txt",
                ("\n".join(checksum_lines) + "\n").encode("utf-8"),
            )
        with zipfile.ZipFile(output_zip, "r") as archive:
            bad = archive.testzip()
            if bad:
                raise RuntimeError(f"ZIP CRC check failed at {bad}")
        digest = sha256(output_zip)
        checksum_path = output_zip.with_suffix(output_zip.suffix + ".sha256")
        checksum_path.write_text(f"{digest}  {output_zip.name}\n", encoding="utf-8")
        return {
            "status": "PASS",
            "zip": str(output_zip),
            "sha256": digest,
            "fileCount": len(entries),
            "uncompressedBytes": total,
            "manifest": manifest,
            "checksumFile": str(checksum_path),
        }
    except Exception:
        output_zip.unlink(missing_ok=True)
        raise


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    inspect_cmd = sub.add_parser("inspect", help="Inspect a genuine Flutter source project.")
    inspect_cmd.add_argument("--source", required=True, type=Path)
    package_cmd = sub.add_parser("package", help="Create a secret-filtered, checksummed source ZIP.")
    package_cmd.add_argument("--source", required=True, type=Path)
    package_cmd.add_argument("--out", required=True, type=Path)
    args = parser.parse_args(argv)

    try:
        if args.command == "inspect":
            report = inspect_project(args.source)
            print(json.dumps(report, indent=2))
            return 0 if report["readyForPackaging"] else 2
        result = package_project(args.source, args.out)
        print(json.dumps({
            "status": result["status"],
            "zip": result["zip"],
            "sha256": result["sha256"],
            "fileCount": result["fileCount"],
            "uncompressedBytes": result["uncompressedBytes"],
            "checksumFile": result["checksumFile"],
        }, indent=2))
        return 0
    except Exception as error:
        print(json.dumps({"status": "ERROR", "error": str(error)}, indent=2), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
