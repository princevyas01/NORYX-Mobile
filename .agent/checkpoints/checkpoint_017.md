# Checkpoint 017 — Exceptional AudioRecord teardown hardening

**Date:** 2026-12-20
**Project:** NORYX Mobile (`com.noryx.mobile`)
**Milestone:** 006, user-tapped local KWS diagnostic and bounded PCM microphone transport
**Stage:** Native source hardening and source-level verification passed; Flutter/Android build and handset acceptance NOT VERIFIED.

## Changes in this checkpoint

1. Corrected all current lifecycle documentation to state actual thread ownership precisely: every AudioRecord hardware call remains off the Android Service main thread, but `NORYX-AudioStop` attempts stop while the `NORYX-AudioCapture` owner performs configuration/start/read/guarded release and may retry stop after the daemon has settled.
2. Hardened `captureWorkerLoop` finalization. The recorder-state inspection and final stop attempt are now wrapped so a non-`Exception` failure cannot skip the single guarded `AudioRecord.release()` attempt.
3. Added a deeper `finally` that schedules the exact reader-exit watcher even when the release attempt or stopping-notification update throws. This preserves the cleanup/acknowledgement path without claiming that an OEM driver necessarily released hardware successfully.
4. Added a new source contract assertion for the nested release/watcher finalizers. The verifier now requires and reports **123/123 PASS**.
5. Added `documentation/MILESTONE_006_STOP_REVIEW.md` with invariants, thread ownership, stop sequence, failure matrix and physical-device acceptance plan.
6. Added the stop-review document to required workspace files and updated resume, state, task tracker, test and delivery reports.

## Verification results

- `python3 -B tooling/verify_workspace.py`: **123/123 PASS**.
- `PYTHONDONTWRITEBYTECODE=1 python3 -B -m unittest tooling.test_package_source -v`: **6/6 PASS**.
- `./tooling/check_kotlin_service_syntax.sh`: **PASS**, Kotlin 1.9.0 compiled the actual `VoiceCaptureService.kt` and `VoiceAudioStream.kt` against explicitly test-only Android/Flutter API facades.
- Python AST parse: **3/3 PASS**.
- Android XML parse: **7/7 PASS**.
- JSON state parse: **2/2 PASS**, root and `.agent` copies identical.
- `pubspec.yaml` YAML syntax: PASS.
- Relative Dart imports: **71/71 paths resolved**.
- `sh -n android/gradlew`: PASS.
- `sh -n tooling/check_kotlin_service_syntax.sh`: PASS.
- `git diff --check`: PASS.

The Kotlin facade compile verifies syntax and internal type consistency only. It does not verify real Android SDK, AndroidX or Flutter embedding signatures, manifest/resource linking, AGP or device runtime.

## Not verified

- `flutter pub get`, `dart format`, `flutter analyze`, `flutter test` (95 declared tests).
- Android Gradle compile, AAPT/resource linking, APK build, install/launch/logcat.
- PowerShell validation/execution, ADB or physical realme device discovery.
- Resolved sherpa AAR/ABI library audit, actual ONNX graph load or positive/negative KWS trials.
- AudioRecord blocked-read, driver error, stop dispatch failure/retry, release failure, Service recreation, EventChannel detach, process-death, battery and thermal instrumentation.

Environment lacks Flutter, Dart, Android SDK/`android.jar`, Gradle executable, ADB, PowerShell and an authorized realme handset. No `pubspec.lock`, APK or model weights exist.

## Git and packaging status

- Branch: `main`.
- Pre-finalization HEAD at checkpoint: `99aeec7c96cbda574f4d4e5c41408ba9b79feadb`.
- Working tree contains source, verifier, test-only facade and documentation changes; final commit and archive packaging are the next exact action.
- Source implementation/recovery commit: `0a3753623ca3a0d5fe0ceba12380993c4d8ba67e`.
- Build-state metadata commit: `38d31daac91ad2f5b948ad5376128ee31e20e0c3`.
- Final archive: 140 entries including its hash manifest; CRC, exact inventory, embedded file hashes and exclusion policy passed; detached sidecar independently verified.
- The release archive omits `.git`, generated caches, secrets, APKs, model weights and nested archives.

## Exact next action

The final source/recovery commit, metadata commit and archive verification have been completed. On a fresh Windows host, continue with Flutter/Android/ADB preflight and physical realme acceptance; do not infer build or device success from this source checkpoint.
