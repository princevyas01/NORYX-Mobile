# Checkpoint 003: static verification and build-helper hardening

- Date: 2026-12-19.
- Verified source-tree commit: `adc1edd6cce72366f474ff4e13bfa5b8747030a3`.
- Branch: `main`.
- Stage: milestone 001 source foundation packaged for handoff; actual Flutter build and handset verification remain blocked.

## Changes since checkpoint 002

- Expanded `tooling/verify_workspace.py` to require the project-level status, development, test and third-party notice files, plus the Windows build helper.
- Hardened `tooling/verify_and_build.ps1`: stage-aware partial report is written even when a stage fails; only a single authorized USB device whose manufacturer identifies as realme is eligible for automatic installation; device diagnostics are captured before installation.
- Corrected research notes: no hard-coded Gemini model ID, sherpa-onnx clearly marked as a future candidate rather than a dependency, voiceprint secure storage clearly marked not implemented, and the `llama_flutter_android` publisher risk noted.
- Added `PROJECT_STATUS.md`, `DEVELOPMENT_LOG.md`, `TEST_RESULTS.md`, `THIRD_PARTY_NOTICES.md` and a refreshed resume prompt.

## Verification run

- `python tooling/verify_workspace.py`: PASS, 12/12 checks.
- Android XML files parsed: 7.
- Project JSON state parsed: 1.
- Relative Dart imports checked: 52, no missing targets.
- Android manifest excludes RECORD_AUDIO, CALL_PHONE, QUERY_ALL_PACKAGES, MANAGE_EXTERNAL_STORAGE and READ_CALL_LOG.
- AccessibilityService `exported=true` plus BIND_ACCESSIBILITY_SERVICE protection: PASS.
- Gradle 9.5.0 SHA-256 constant consistency: PASS.
- Source text control-byte scan: PASS.
- `sh -n android/gradlew`: PASS.
- Python YAML parsing of pubspec: PASS.
- JSON parsing of BUILD_STATE: PASS.
- `git diff --cached --check`: PASS.

## What was not verified

The Flutter SDK, Dart SDK, Android SDK, Gradle executable, ADB and PowerShell are absent. The realme handset is not connected. DNS lookup to the Flutter storage host failed during the environment probe. Therefore `flutter pub get`, formatting, analyzer, Flutter tests, Gradle build, APK creation, ADB installation, launch and scenario testing were NOT RUN.

Voice capture/KWS/VAD/ASR/owner speaker verification/TTS, Gmail OAuth, routines and SAF document handling are not implemented. The GGUF service adapter has not been compiled or exercised. No model assets or APK exist.

## Exact next action

On the Windows development host, install Flutter stable and Android SDK Platform 36 + platform tools + NDK r27 + Java 17. Connect and authorize the physical realme phone. Run `python tooling/verify_workspace.py` and `tooling\verify_and_build.ps1`. Fix real dependency/compiler failures, then inspect the actual phone hardware before choosing AI models.
