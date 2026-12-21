# Checkpoint 016 — Kotlin native syntax compile and unexpected-failure cleanup

**Date:** 2026-12-20
**Project:** NORYX Mobile (`com.noryx.mobile`)
**Milestone:** 006, user-tapped local KWS diagnostic and bounded PCM microphone transport
**Stage:** source reviewed; Kotlin service/stream facade compile passed; Android/Flutter build and handset acceptance NOT VERIFIED.

## Changes in this checkpoint

1. Added `tooling/check_kotlin_service_syntax.sh` and minimal test-only Android/Flutter API facades under `tooling/kotlin_syntax_stubs/`.
2. Ran Kotlin 1.9.0 against the actual `VoiceCaptureService.kt` and `VoiceAudioStream.kt`. The compile exited 0. This checks Kotlin syntax and internal type consistency against the declared facade methods, not real Android/AndroidX/Flutter API compatibility.
3. Hardened `captureWorkerLoop` `finally`: if an unexpected non-`Exception` throwable bypasses the regular catch while `running` remains true, mark the capture as unexpectedly terminated, set `running=false`, and retain the visible stopping notification until cleanup and reader exit.
4. Added source assertions. Latest verifier: **122/122 PASS**.
5. Normalized trailing whitespace in current generated reports. `git diff --check` passes with standard settings.

## Verification results

- `python3 -B tooling/verify_workspace.py`: **122/122 PASS**.
- `PYTHONDONTWRITEBYTECODE=1 python3 -B -m unittest tooling.test_package_source -v`: **6/6 PASS**.
- `./tooling/check_kotlin_service_syntax.sh`: **PASS**, Kotlin 1.9.0, two changed native source files, test-only API facades.
- `sh -n android/gradlew`: PASS.
- `sh -n tooling/check_kotlin_service_syntax.sh`: PASS.
- `git diff --check`: PASS.
- Previous structural validations: Python AST 3/3, Android XML 7/7, state JSON 2/2, pubspec YAML parse, 71 relative Dart import targets.

## Not verified

- `flutter pub get`, `dart format`, `flutter analyze`, `flutter test` (95 declared tests).
- Real Android SDK/AndroidX/Flutter embedding compile or Gradle build.
- Manifest/resource linking, APK generation, ADB install/launch.
- ADB connection to a physical realme phone, actual KWS weights or runtime load.
- AudioRecord behavior under blocking read, stop, driver faults, process death, Activity/engine detach, stop/re-arm, thermal and battery conditions.

Environment still lacks Flutter, Dart, Android SDK/`android.jar`, Gradle executable, ADB, PowerShell and a realme device. No `pubspec.lock`, APK, model weights or device report exists.

## Current Git state at checkpoint creation

Source edits and state documents are present in the working tree; commit is deferred until final verification completes. Run `git status --short` and `git rev-parse HEAD` before committing or packaging.

## Exact next action

Run the complete source/static/test/facade verification sequence again; verify JSON state files and archive tests; run `git diff --check`; commit all source and recovery documents; package with `tooling/package_source.py` to `NORYX_MOBILE_FLUTTER_MILESTONE_006_REVIEWED.zip`; validate the SHA-256 sidecar, ZIP CRC, internal file manifest and exclusions. Then hand off the Windows Flutter/Android/ADB/realme acceptance gate. Do not proceed to production speaker verification or voice commands until this milestone is built and instrumented on-device.
