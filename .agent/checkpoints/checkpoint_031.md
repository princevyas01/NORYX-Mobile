# Checkpoint 031 — M010.1 APK/device compatibility and timeout hardening

**Date:** 2026-12-20
**Project:** NORYX Mobile (`com.noryx.mobile`)
**Source baseline:** `NORYX_MOBILE_FLUTTER_MILESTONES_009_010_SOURCE.zip` (archive excludes Git history; repository history reinitialized from this source snapshot)
**Local Git implementation commit:** `b85db5a4987ae600fd40892e83fc412b02158589` (`Implement M010.1 APK device compatibility gate`)
**Latest documentation metadata:** source recovery files track the implementation commit; use `git rev-parse HEAD` for current checkout HEAD.
**Milestone:** M010.1
**Checkpoint status:** Source implementation complete and deterministic tests pass. Windows Flutter/Android build and physical realme acceptance remain blocked by missing toolchain/device.

## Problem found during audit

M010 verified the APK and positively identified a USB realme device before installation, but it did not compare the APK's declared `minSdk` or native ABI set with the selected device's Android API and supported ABIs before `adb install`. The shared subprocess runner also allowed `subprocess.TimeoutExpired` to escape the CLI's controlled error handling.

## Implementation

- `tooling/acceptance_tools.py`
  - Parse `aapt dump badging` native-code entries into a normalized ABI list.
  - Add `validate_device_apk_compatibility()`.
  - Before `adb install`, require a numeric device API and verify `device API >= APK minSdk`.
  - For native APKs, require device ABI evidence and at least one supported ABI intersection.
  - Fail closed before install on unknown/incompatible API or ABI evidence. Pure managed APKs without native ABI metadata do not fail solely due to missing ABI information.
  - Convert 180-second native-command timeouts into sanitized `RuntimeError` messages that identify only the executable name and timeout; do not echo argv/device serial.
  - Report compatibility decision after a successful install path.
- `tooling/test_acceptance_tools.py`
  - Added API compatibility pass/reject tests, missing API reject, ABI pass/mismatch/missing tests, API and ABI integration-path install refusal tests, and timeout redaction regression.
  - Acceptance suite is now 25 tests.
- `tooling/verify_workspace.py`
  - Added static requirements for compatibility gate and sanitized timeout behavior.
  - Updated authoritative checkpoint pointer to 031.
- Documentation and recovery files updated, including M010.1 research, decisions, state, task tracker, resume instructions and delivery/test mirrors.

## Verification actually executed

- `python3 -B -m unittest tooling.test_acceptance_tools -v`: **25/25 PASS**.
- `python3 -B -m unittest tooling.test_package_source -v`: **7/7 PASS**.
- `python3 -B tooling/verify_workspace.py`: **168/168 PASS** (after checkpoint pointer update; final rerun required after packaging metadata update).
- Python AST/source compilation: PASS where executed.
- Android XML parsing: PASS where executed.
- Project JSON and pubspec YAML syntax parsing: PASS where executed.
- `bash -n android/gradlew tooling/check_kotlin_service_syntax.sh tooling/check_kotlin_reminder_syntax.sh`: PASS.
- Kotlin microphone service/stream sources compile against test-only Android/Flutter API facades: PASS.
- Kotlin reminder rule smoke: 9 assertions PASS.
- Full reminder lifecycle facade harness did not complete within the current command timeout. Prior checkpoint 030 records 9 policy + 52 lifecycle assertions passing in the source workspace; this latest rerun does not independently reconfirm the 52 lifecycle stage.

## Not executed / blockers

- Flutter and Dart SDK unavailable: no Pub resolution, no genuine `pubspec.lock`, Dart format/analyze and all 156 Dart tests NOT RUN.
- Android SDK and Gradle executable unavailable: no APK build or real APK signature/alignment check.
- PowerShell/pwsh unavailable: Windows preflight/build scripts not parsed or run.
- ADB and physical realme phone unavailable: no real device discovery/install/launch or feature regression tests.
- No model weights, APK, device report or release signing key exists in this archive.

## Security state

Production voice commands remain disabled. M006 stays a user-tapped KWS diagnostic. Owner speaker verification, authenticated post-wake command capture, VAD/ASR/TTS and session-bound voice authorization are not operational. Gemini remains opt-in with fresh per-task consent. Calls remain exact-target confirmation plus `ACTION_DIAL`.

## Exact next action

On Windows, run `tooling\\verify_build_environment.ps1`, resolve Flutter/Android SDK prerequisites, then run `tooling\\verify_and_build.ps1`. Require a real Pub lockfile, format/analyze, all 156 Dart tests, APK build and actual APK verification. Then use read-only M010 realme discovery; after reviewing identity/resource output, use explicit install/launch. M010.1 will check API/minSdk and native ABI compatibility before install. Exercise M006/M007/M008.1 physical regressions. Do not begin speaker verification or enable production voice commands before this gate passes.
