# Checkpoint 029 — M008.1 final source verification and archive preparation

**Project:** NORYX Mobile (`com.noryx.mobile`)
**Date:** 2026-12-20
**Branch:** `master`
**Accepted source baseline:** `bea9313` (M007.4)
**M008.1 source commit:** `749f8a3f2d80eaf687c5e200a1cd2782c7ecd128` on `master`
**Checkpoint metadata commit before archive report:** `ec482979e4e3ebdf20da18c8b31f8275f1e5611f`
**Milestone:** M008.1 durable local reminder recovery

## Implemented scope

M008.1 adds a bounded durable native reminder ledger, persist-before-arm behavior, immutable ID-keyed PendingIntents, inexact idle-safe AlarmManager scheduling, reminder-only boot restoration, overdue-while-powered-off `missed` classification, SQLite/native reconciliation, notification-before-terminal-commit, explicit notification-disabled `blocked` state and transactional terminal outcome synchronization. Follow-up hardening adds commit-before-alarm-cancel ordering, a persistent boot-recovery retry marker for terminal-ledger saturation, a bounded cancelled-ID sweep, fail-closed corrupt/oversized ledger handling, immutable terminal IDs and read-only `Settings.Global.BOOT_COUNT` reboot detection after force-stop.

Boot restoration does not start the assistant or microphone. Production voice commands remain blocked.

## Latest source-only checks actually executed

- `PYTHONDONTWRITEBYTECODE=1 python3 -B tooling/verify_workspace.py`: **162/162 PASS**.
- `PYTHONDONTWRITEBYTECODE=1 python3 -B -m unittest tooling.test_package_source -v`: **7/7 PASS**.
- Python AST parse: **3/3 PASS**.
- Android XML parse: **7/7 PASS**; project JSON parse **2/2 PASS**; YAML syntax **2/2 PASS**; 74/74 relative Dart import paths resolve. The workspace checker performs the latter parser/path checks.
- `bash -n android/gradlew tooling/check_kotlin_service_syntax.sh tooling/check_kotlin_reminder_syntax.sh`: **PASS**.
- Kotlin microphone service/stream facade compile: **PASS** using test-only Android/Flutter API stubs.
- Kotlin reminder rules/harness: **9 policy + 52 lifecycle assertions PASS**, and scheduler/receivers compile against test-only Android/JSON facades.
- `git diff --check`: **PASS**.

These are source/static/fake-platform checks. The Kotlin facades are not Android SDK/AGP compilation or real-device behavior tests.

## Not run / blockers

- 156 Dart test declarations: **NOT RUN**.
- Flutter Pub resolution, `dart format`, `flutter analyze`: **NOT RUN** because Flutter/Dart are unavailable.
- Android Gradle/AAPT debug APK: **NOT RUN** because Android SDK and Gradle are unavailable.
- ADB installation, actual realme discovery and physical reboot/force-stop/Doze/notification/OEM tests: **NOT RUN** because ADB and the handset are unavailable.
- No APK, signed release, model weights or device acceptance is claimed.

## Exact next action

Package the committed source/recovery stage with `tooling/package_source.py` as `NORYX_MOBILE_FLUTTER_MILESTONE_0081_REMINDER_RECOVERY.zip`, create the detached SHA-256 sidecar, independently extract into a clean directory, and rerun the source checker, packager tests and Kotlin facade harnesses. Then stop at the Windows Flutter/Android/ADB/physical realme acceptance gate.

## Cumulative archive acceptance

- Archive: `NORYX_MOBILE_FLUTTER_MILESTONE_0081_REMINDER_RECOVERY.zip`.
- Candidate ZIP: 174 entries (173 project source/documentation files plus `SOURCE_ARCHIVE_MANIFEST.sha256`). ZIP CRC, unique safe paths, symlink absence, exact manifest coverage, 173/173 SHA-256 entries and detached sidecar all PASS.
- Executable metadata preserved for `android/gradlew`, `tooling/check_kotlin_service_syntax.sh` and `tooling/check_kotlin_reminder_syntax.sh`.
- Fresh extraction to `/mnt/data/noryx_m0081_acceptance`: all 173 extracted project files match their archived SHA-256 digests.
- Extracted source checker 162/162 PASS; packager unit tests 7/7 PASS; shell syntax PASS; Kotlin service facade compile PASS; reminder harness 9 rule + 52 scheduler/receiver lifecycle assertions PASS.
- The archive is source-only. 156 Dart tests remain NOT RUN; Pub, format/analyze, Android APK, ADB and physical device gates remain NOT RUN.
