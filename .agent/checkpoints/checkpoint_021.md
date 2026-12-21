# Checkpoint 021 — M007.1 audit-journal reliability hardening

**Date:** 2026-12-20  
**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Branch:** `main`  
**Base commit:** `1f59d6ad5e1ced8dd6af28a90adf191b392385ea` (M007 archive acceptance)  
**Status:** M007.1 source addendum implemented; source-only verification passed. New Dart tests, Flutter/Android build and realme device acceptance are NOT VERIFIED.

## Scope and rationale

Do not treat this as a new product milestone. The accepted plan requires Windows Flutter/Android toolchain resolution and physical realme acceptance before the next Android integration milestone. That toolchain and device are not available in this authoring environment.

A source-level review of the M007 pre-dispatch audit trail found that concurrent writes/readbacks were not explicitly serialized and the log had no active-size/event-size bounds. M007.1 hardens that same boundary without adding capabilities or enabling voice actions.

## Source changes

- `lib/core/services/runtime_journal.dart`
  - Serializes appends and `readRecent` through a single FIFO future chain.
  - Recovers the queue after a failed operation while returning the original error to that caller.
  - Limits event names to 80 characters and encoded records to 8 KiB.
  - Rotates a 256 KiB active `runtime.jsonl` to one `runtime.previous.jsonl` segment.
  - Limits `readRecent` to 500 lines (150 default).
  - Migrates oversized pre-M007.1 logs by retaining only complete, bounded tail records.
  - Detects and isolates an interrupted final JSONL append before writing the next record; malformed/incomplete diagnostic lines are skipped.
  - Adds a test-only injected support directory and configurable limits.
- `test/runtime_journal_test.dart`
  - Nine cases for uninitialized fail-closed write, concurrent JSONL writes, oversized-event rejection and queue recovery, bounded rotation, legacy oversized-log migration, interrupted-tail recovery, bounded recent reads, and validation failure recovery.
- `tooling/verify_workspace.py`
  - Three new source-contract checks cover serialization, bounds/rotation, and the nine Dart regression test declarations.
- Updated `.agent` state/recovery, task tracker, worklog, decisions, build report, user-facing status/report and security documentation.

## Verification performed

- `python3 -B tooling/verify_workspace.py`: **142/142 PASS**.
- `python3 -B -m unittest tooling.test_package_source -v`: **7/7 PASS**.
- Python AST parse for all three `tooling/*.py`: **3/3 PASS**.
- `sh tooling/check_kotlin_service_syntax.sh`: **PASS**, test-only Android/Flutter API facades only.
- `sh -n android/gradlew`: **PASS**.
- `git diff --check`: **PASS** after documentation and source updates.
- M007 ZIP detached SHA-256 sidecar, ZIP CRC and extraction were independently checked before editing. A new M007.1 archive still needs packaging and clean-extraction acceptance.

## Not run / blockers

- Nine newly declared `RuntimeJournal` tests are NOT RUN.
- Full 130 declared Dart tests NOT RUN.
- `dart format`, `flutter analyze`, `flutter test`, `flutter pub get`, lockfile generation and dependency resolution NOT RUN.
- Android Gradle build, AAPT linking, debug APK, install, launch/logcat, ADB report and physical handset tests NOT RUN.
- Flutter/Dart, Android SDK, Gradle, ADB, PowerShell and a realme handset are absent here.

## Security boundaries retained

- Only interactive UI principal remains enabled.
- Voice, LLM, background and external integration principals remain denied.
- `ACTION_DIAL` remains the only phone handoff.
- Mandatory pre-dispatch audit errors still block action dispatch.
- Journal is app-private but NOT encrypted or tamper-proof. Rotation is bounded retention, not forensic assurance.
- `VoiceAuthService.isOperational` remains false; production voice commands remain disabled.

## Exact next action

The current test inventory is 130 declarations (95 M006/earlier + 26 M007 + 9 M007.1); every Dart test remains NOT RUN.

On the Windows 11 host, execute `tooling\\verify_build_environment.ps1`, connect and authorize the physical realme device over USB, execute `tooling\\collect_device_report.ps1`, then `tooling\\verify_and_build.ps1`. Resolve the first real Pub/analyzer/test/Gradle failure, generate and commit `pubspec.lock`, run the full 130-test Dart suite, build/install the debug APK, and execute M006/M007/M007.1 acceptance on the actual handset. Only after that gate may the owner speaker-verification milestone begin.
