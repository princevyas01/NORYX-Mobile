# Checkpoint 022 — M007.1 source archive accepted

**Date:** 2026-12-20
**Project:** NORYX Mobile (`com.noryx.mobile`)
**Source stage:** M007 Action Security + M007.1 audit-journal reliability hardening
**Status:** M007.1 source archive accepted after independent clean extraction. Flutter/Dart, Android build and physical realme acceptance remain NOT VERIFIED.

## Source and archive acceptance

- Reviewed input archive: `NORYX_MOBILE_FLUTTER_M0071_AUDIT_HARDENING_CANDIDATE.zip`; detached sidecar matched before repackaging.
- Input archive: 150 entries including internal manifest, 149 manifest-covered source files. ZIP CRC, unique paths, exact manifest coverage and all 149 file hashes passed.
- Executable metadata retained for `android/gradlew` and `tooling/check_kotlin_service_syntax.sh` (`0755`).
- Independently extracted into a new directory; all 150 extracted file bytes matched ZIP contents.
- Fresh extracted `tooling/verify_workspace.py`: 142/142 PASS.
- Fresh extracted source packager unit tests: 7/7 PASS.
- Python AST: 3/3; Android XML parse: 7/7; JSON parse: 2/2; Pubspec YAML syntax: PASS; relative Dart imports: 74/74; shell syntax: PASS.
- Kotlin 1.9.0 facade compile for M006 service/stream: PASS against test-only Android/Flutter API facades only.

## M007.1 changes accepted

- FIFO serialization for journal append/read operations with queue recovery after failures.
- Event-name and encoded-record bounds; required writes remain fail-closed.
- Best-effort diagnostics no longer propagate journal failures into unrelated operations.
- 256 KiB active-log rotation, one prior segment, bounded migration/readback, interrupted-tail handling.
- Nine journal Dart test declarations added.

## Not run

- All 130 Dart tests remain NOT RUN.
- `dart format`, `flutter analyze`, `flutter test`, `flutter pub get`, dependency resolution and `pubspec.lock` generation remain NOT RUN.
- Real Android SDK/AGP build, AAPT linking, APK build, ADB install/launch/logcat and physical realme tests remain NOT RUN.
- Flutter, Dart, Android SDK, Gradle, PowerShell, ADB and realme handset are unavailable in this authoring environment.

## Security constraints unchanged

- Only interactive UI principal is enabled. Voice, LLM, background and external integration principals remain denied.
- Calls use exact one-use user confirmation and `ACTION_DIAL` only.
- Required pre-dispatch audit failure blocks action dispatch.
- Journal is operational logging, not encrypted or tamper-proof.
- Owner voice verification/session grants and Android BiometricPrompt are not implemented. Production voice commands remain DISABLED.

## Exact next action

On Windows 11 run `tooling\verify_build_environment.ps1`, authorize the physical realme over USB, run `tooling\collect_device_report.ps1`, then `tooling\verify_and_build.ps1`. Fix actual Pub/analyzer/test/Gradle errors, generate `pubspec.lock`, run the full 130-test Dart suite, build/install APK, and execute M006/M007/M007.1 device acceptance. Only after this gate should owner speaker-verification integration begin.
