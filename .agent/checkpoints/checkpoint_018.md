# Checkpoint 018 — Portable source archive executable permissions

**Date:** 2026-12-20
**Project:** NORYX Mobile (`com.noryx.mobile`)
**Milestone:** 006, source delivery/recovery follow-up
**Stage:** ZIP packager fix implemented and unit-tested; final archive regeneration and extracted-archive verification pending.

## Finding

The first test of the actual extracted M006 ZIP showed that the archive writer normalized every ZIP file mode to `0644`. The initial permission-preservation repair still read the `file` variable left over from the earlier file collection loop, so it applied the last source file's mode to every entry. The actual release archive therefore still left `tooling/check_kotlin_service_syntax.sh` non-executable. CRC and per-file hashes passed, but the extracted developer workflow had a portability defect.

## Changes

1. `tooling/package_source.py` now carries each file's mode alongside its payload while collecting archive entries. The writer sets `0755` on executable files and `0644` on ordinary source/manifest files without relying on a stale loop variable.
2. `tooling/test_package_source.py` verifies the launcher is `0755` and the ordinary Dart source and internal manifest remain `0644` after writing the ZIP.
3. `tooling/verify_workspace.py` statically requires per-entry mode tracking in the archive writer.
4. Delivery, recovery and status documents updated. Historical checkpoints 015-017 retain their contemporaneous test counts; checkpoint 018 records the new counts.

## Verification

- Current `python3 -B tooling/verify_workspace.py`: **124/124 PASS**.
- Current `PYTHONDONTWRITEBYTECODE=1 python3 -B -m unittest tooling.test_package_source -v`: **7/7 PASS**.
- The first extracted-archive run did execute workspace checker **123/123** and packager tests **6/6**, then failed to execute the Kotlin helper because its ZIP file mode was `0644`. A first packaging fix still used the stale collection-loop variable, applying one file's mode to all entries; the current writer carries the mode per entry and the regression test covers both executable and regular files.
- The Kotlin service/stream facade compile passes when invoked in the source workspace. After repackaging, rerun it directly from the extracted final ZIP to verify launcher permissions.
- Flutter/Dart tests, actual Android SDK/AGP build, APK, ADB install and realme device tests remain NOT RUN.

## Source/archive commit

- Intermediate permission-handling commit: `91d8dde3c508ce93bfe5a08476be68397667d1fe`.
- Final per-entry ZIP mode implementation commit: `43fa24099a8d16c1b47a13a31921a8e0cfdbef18`.
- Build-state provenance is updated to the final source commit. The final metadata commit follows; inspect `git rev-parse HEAD` in the extracted project to see it.

## Exact next action

Regenerate `NORYX_MOBILE_FLUTTER_MILESTONE_006_REVIEWED.zip`; extract to a fresh temporary directory; check `android/gradlew` and `tooling/check_kotlin_service_syntax.sh` have executable archive modes; run both directly from the extracted tree; then verify ZIP CRC, internal per-file SHA manifest, exclusions and detached ZIP SHA-256 sidecar. Only then mark archive integrity PASS in the final Build State.
