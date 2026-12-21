# Checkpoint 014 — M006 source review and Git provenance handoff

**Date:** 2026-12-20  
**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Current stage:** M006 source complete to documented boundary; build/runtime/device acceptance not verified.  
**Git branch:** `main`  
**Source baseline commit:** `80f5a05eab0f642e93f699eb61e228562fb15df7`  
**APK / lockfile / model weights:** none.

## Latest source changes

- Removed any main-thread fallback for native `AudioRecord.stop()` / `release()` when the stop-worker cannot be created/started.
- Added `AUDIO_STOP_DISPATCH_FAILED`, retained lease behavior and explicit stop retry against the old Service owner.
- Confirmed correlated STOPPED event remains gated on reader exit and release attempt.
- Added structural assertions for this failure path and retry semantics.
- Documented the remaining synchronous AudioRecord startup operations in the Service start callback.
- Refreshed status, tracker, worklog, resume, test and delivery documentation.

## Latest executed checks

- Static workspace checker: **108/108 PASS**.
- Source package tests: **6/6 PASS**.
- Python tooling AST parse: **3/3 PASS**.
- Android XML parse: **7/7 PASS**.
- State JSON parse: **2/2 PASS**.
- `pubspec.yaml` YAML parse: PASS.
- Relative Dart imports: 71 paths resolved.
- `sh -n android/gradlew`: PASS.
- Git staged whitespace check: PASS with `core.whitespace=-blank-at-eol` to preserve intentional Markdown hard line breaks.

## Tests and device verification not run

95 Dart test cases are declared but not run. Flutter/Dart, Android SDK/`android.jar`, Gradle executable, ADB, PowerShell and a physical realme device are unavailable. No Pub lockfile, APK, resolved sherpa AAR/ABI audit, KWS model weights, real model load, microphone behavior, latency, false-accept/reject, thermal or battery result exists.

## Remaining known risks

- `AudioRecord.getMinBufferSize()`, construction and `startRecording()` are synchronous in the Service start callback. Move them to a cancellable background startup state machine after an Android build toolchain is available.
- Native stop guarantees only a reader-exit observation plus release attempt. OEM driver behavior needs real instrumentation.
- Production speaker verification, command capture, ASR, TTS, voice authorization, Gmail OAuth and routines are not completed.

## Exact next action

On Windows run `tooling\\verify_build_environment.ps1`; connect/authorize the physical realme phone and run `tooling\\collect_device_report.ps1`; run `tooling\\verify_and_build.ps1`. Fix actual Pub/analyzer/test/Gradle failures and generate the real lockfile. Then audit sherpa native artifacts, move AudioRecord startup off-main, and perform the KWS microphone/test matrix on the handset.
