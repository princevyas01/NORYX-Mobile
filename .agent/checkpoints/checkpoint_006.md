# Checkpoint 006: milestone 002 source committed

- Project: NORYX Mobile (`com.noryx.mobile`).
- Date: 2026-12-19.
- Branch: `main`.
- Source commit: `fe91ca46ba2fa6f495ed701f7df0b197b46409c6`.
- Commit message: `feat: harden Gemini consent and model imports`.
- Previous source checkpoint: `45170d2740b027d4dfc7e3fd53fdeae0105cd38d`.
- Stage: milestone 002 source hardening committed; packaging/recovery metadata completed; build verification still blocked.

## Committed implementation

- Gemini credential-store interface allows deterministic unit tests without platform secure-storage access.
- Persisted Gemini enablement defaults to false. The UI has a separate opt-in switch.
- Gemini API-key validation requires an explicit validation confirmation in the settings screen.
- Generation requests display the exact task text, reason and destination. Grants are single-use, expire after two minutes, and are consumed before asynchronous work so duplicate calls cannot race.
- Gemini service refuses validation and generation while disabled and re-checks the gate immediately before HTTP dispatch.
- Model IDs from storage are revalidated before URL construction.
- Removing the API key closes the integration gate before deleting credentials.
- Preflight/storage errors are surfaced in the chat UI. Diagnostic write failures do not misreport already committed enable/key changes.
- Model imports sanitize leaf names, reject reserved manifest/staging names, avoid collisions, stage in `.part` files, calculate SHA-256 and clean staged/copied files if the manifest update fails.
- Manifest status continues to state `imported_not_runtime_verified`.
- Only `GeminiService` uses `package:http`; Android cleartext traffic is disabled.
- Twelve Dart test cases are defined for model/domain and Gemini network-policy behavior.
- Root `BUILD_STATE.json` and `DECISIONS.md` mirror the authoritative `.agent/` files for the explicit project handoff requirements.

## Verification

- `python tooling/verify_workspace.py`: PASS, 23/23, including root recovery mirrors and sole-network-client assertions.
- `git diff --check`: PASS before source commit.
- `sh -n android/gradlew`: PASS.
- `pubspec.yaml` YAML parse: PASS.
- `.agent/BUILD_STATE.json` JSON parse: PASS.
- Seven Android XML resources parse: PASS.
- 52 relative Dart imports resolve: PASS.
- Dart formatting/analyzer/tests: NOT RUN (Flutter/Dart absent).
- Android build/APK/ADB/device behavior: NOT RUN (Android SDK, ADB and physical phone absent).

## Blockers and exact next action

1. Install Flutter stable and Dart on the Windows development machine.
2. Install Android SDK Platform 36, Build Tools, Platform Tools, NDK r27 and Java 17.
3. Connect the physical realme phone; run `adb devices -l` and inspect exact hardware.
4. Run `tooling\\verify_and_build.ps1`. Resolve `flutter pub get`, `dart format`, `flutter analyze`, `flutter test` and APK compile failures in order.
5. Do not proceed to voice/model sizing before build baseline and physical device discovery pass.

No APK, model weights or physical-device test evidence exists at this checkpoint.
