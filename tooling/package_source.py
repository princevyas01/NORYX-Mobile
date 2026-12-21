#!/usr/bin/env python3
"""Create a deterministic, source-only NORYX ZIP with SHA-256 inventory."""
from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path, PurePosixPath
import stat
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
MANIFEST_NAME = "SOURCE_ARCHIVE_MANIFEST.sha256"
FIXED_ZIP_TIME = (2026, 12, 20, 0, 0, 0)
EXCLUDED_DIRS = {
    ".git", ".dart_tool", ".gradle", "build", "__pycache__", ".idea",
    ".venv", "venv", "node_modules", "coverage", ".pytest_cache",
}
EXCLUDED_NAMES = {
    "local.properties", "key.properties", "gradle.properties.local",
    "credentials.json", "client_secret.json", "token.json",
    "google-services.json", "google-services.plist", "google-services-info.plist",
    "secrets.json", "service-account.json",
    "service_account.json", "secrets.properties", "credentials.properties",
    "id_rsa", "id_ed25519", "known_hosts",
}
EXCLUDED_SUFFIXES = {
    ".apk", ".aab", ".jks", ".keystore", ".p12", ".pfx", ".pem",
    ".key", ".p8", ".mobileprovision", ".onnx", ".gguf", ".pt",
    ".pth", ".safetensors", ".tflite", ".wav", ".mp3", ".m4a",
    ".so", ".aar", ".zip", ".7z", ".tar", ".gz", ".db", ".sqlite",
    ".sqlite3", ".log", ".tmp", ".part",
}


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def is_excluded(path: Path) -> bool:
    """Filter secrets, model weights, generated output and filesystem links."""
    rel = path.relative_to(ROOT)
    if any(part in EXCLUDED_DIRS for part in rel.parts):
        return True
    name = path.name.casefold()
    if name in {item.casefold() for item in EXCLUDED_NAMES}:
        return True
    if name == ".env" or name.startswith(".env."):
        return True
    if name.startswith(("client_secret", "service_account", "service-account")):
        return True
    if path.suffix.lower() in EXCLUDED_SUFFIXES or name.endswith(".sha256"):
        return True
    if path.is_symlink():
        return True
    return False


def collect_files() -> list[Path]:
    files = [
        path for path in ROOT.rglob("*")
        if path.is_file() and not is_excluded(path) and path.name != MANIFEST_NAME
    ]
    return sorted(files, key=lambda p: p.relative_to(ROOT).as_posix())


def _atomic_write(destination: Path, payload: bytes) -> None:
    destination.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary_name = tempfile.mkstemp(
        prefix=f".{destination.name}.", suffix=".part", dir=destination.parent
    )
    temporary = Path(temporary_name)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(payload)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, destination)
    except Exception:
        temporary.unlink(missing_ok=True)
        raise


def write_zip(output: Path) -> tuple[int, str]:
    output = output.expanduser().resolve()
    root = ROOT.resolve()
    if output == root or root in output.parents:
        raise ValueError("Output ZIP must be outside the source workspace.")

    files = collect_files()
    if not files:
        raise RuntimeError("Refusing to create an empty source archive.")

    entries: list[tuple[str, bytes, int]] = []
    manifest_lines: list[str] = []
    for file in files:
        relative = file.relative_to(ROOT).as_posix()
        payload = file.read_bytes()
        mode = stat.S_IMODE(file.stat().st_mode)
        file_mode = 0o100755 if mode & stat.S_IXUSR else 0o100644
        entries.append((relative, payload, file_mode))
        manifest_lines.append(f"{sha256(payload)}  {relative}")
    manifest_payload = ("\n".join(manifest_lines) + "\n").encode("utf-8")
    entries.append((MANIFEST_NAME, manifest_payload, 0o100644))

    output.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary_name = tempfile.mkstemp(
        prefix=f".{output.name}.", suffix=".part", dir=output.parent
    )
    os.close(fd)
    temporary = Path(temporary_name)
    try:
        with zipfile.ZipFile(
            temporary, "w", compression=zipfile.ZIP_DEFLATED,
            compresslevel=9, strict_timestamps=True
        ) as archive:
            for name, payload, file_mode in entries:
                info = zipfile.ZipInfo(name, date_time=FIXED_ZIP_TIME)
                info.compress_type = zipfile.ZIP_DEFLATED
                info.create_system = 3
                # Preserve executable bits for checked-in POSIX launchers such
                # as gradlew and diagnostic shell scripts, while keeping
                # ordinary source/manifest files non-executable.
                info.external_attr = file_mode << 16
                info.flag_bits |= 0x800
                archive.writestr(
                    info, payload,
                    compress_type=zipfile.ZIP_DEFLATED,
                    compresslevel=9,
                )

        with zipfile.ZipFile(temporary, "r") as archive:
            bad_entry = archive.testzip()
            if bad_entry is not None:
                raise RuntimeError(f"ZIP CRC verification failed at {bad_entry}")
            names = archive.namelist()
            if len(names) != len(set(names)):
                raise RuntimeError("ZIP contains duplicate paths.")
            if MANIFEST_NAME not in names:
                raise RuntimeError("ZIP manifest is missing.")
            if any(part in EXCLUDED_DIRS for name in names for part in PurePosixPath(name).parts):
                raise RuntimeError("ZIP contains an excluded build/cache/Git directory.")
            listed: dict[str, str] = {}
            for line in archive.read(MANIFEST_NAME).decode("utf-8").splitlines():
                digest, relative = line.split("  ", 1)
                listed[relative] = digest
            expected_names = set(names) - {MANIFEST_NAME}
            if set(listed) != expected_names:
                raise RuntimeError("ZIP manifest does not enumerate the archive contents exactly.")
            for relative, digest in listed.items():
                if sha256(archive.read(relative)) != digest:
                    raise RuntimeError(f"ZIP manifest hash mismatch: {relative}")

        os.replace(temporary, output)
    except Exception:
        temporary.unlink(missing_ok=True)
        raise

    digest = sha256(output.read_bytes())
    sidecar = output.with_suffix(output.suffix + ".sha256")
    _atomic_write(sidecar, f"{digest}  {output.name}\n".encode("ascii"))
    return len(entries), digest


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--output",
        type=Path,
        default=ROOT.parent / "NORYX_MOBILE_FLUTTER_MILESTONE_006_SOURCE.zip",
        help="Output ZIP path (default: sibling of the source directory).",
    )
    args = parser.parse_args()
    count, digest = write_zip(args.output)
    output = args.output.expanduser().resolve()
    print(f"Archive: {output}")
    print(f"Files including internal hash manifest: {count}")
    print(f"SHA-256: {digest}")
    print(f"Sidecar: {output.with_suffix(output.suffix + '.sha256')}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
