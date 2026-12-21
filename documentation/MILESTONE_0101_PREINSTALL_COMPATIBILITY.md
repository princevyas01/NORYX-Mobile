# M010.1 — Pre-install compatibility and command-boundary hardening

**Status:** Implemented and source-tested. No real APK or physical Android device is available in this environment; real installation remains unverified.

## Why this milestone exists

The M010 runner verified the APK's package, SDK metadata, signature and alignment, then confirmed that the connected device was a realme USB handset. However, its install path did not compare the APK's declared minimum API level or native ABI set with the selected handset before invoking `adb install`. Android's package manager would normally reject an incompatible APK, but NORYX's acceptance tool should explain the incompatibility and refuse before starting a mutating install command.

## Changes

### Device/APK compatibility gate

- `aapt dump badging` now parses native ABI entries into a normalized list instead of retaining an opaque string.
- Before `adb install -r`, the runner requires a numeric device API level and compares it with the verified APK `minSdk`.
- If APK native ABI metadata exists, the runner requires a known device ABI list and at least one intersection.
- If the device API is missing, below `minSdk`, or its ABI list is unknown/incompatible for a native APK, installation is refused before `adb install`.
- Pure Java/Dart APKs without native-code metadata do not fail solely because an ABI list is empty.
- Successful install output reports the API/minSdk and native ABI decision. Device reports still omit ADB serials.

### Command timeout behavior

- The common native command runner retains its 180-second timeout.
- `subprocess.TimeoutExpired` now becomes a controlled `RuntimeError`, handled by the CLI's fail-closed error path.
- Timeout messages identify only the executable name and timeout duration. They do not echo argv, ADB serials, file paths passed in arguments or future credential-bearing arguments.
- A timeout is never interpreted as a successful install or discovery.

## Verification

- Acceptance-tool tests: 25/25 PASS using synthetic APK metadata and fake ADB/Build-Tools responses.
- New tests cover API below minSdk, missing API metadata, matching and mismatching ABIs, missing device ABI metadata for a native APK, CLI refusal before `adb install`, and sanitized command timeouts.
- Workspace source-contract checks: 168/168 PASS.
- Source packager tests: 7/7 PASS.
- Python AST, Android XML, JSON/YAML syntax and relative Dart import checks are reported in `.agent/TEST_REPORT.md`.

## Evidence boundary

These are deterministic source-tool tests. They do not verify the real `aapt`, `apksigner`, `zipalign`, ADB protocol, Android package manager or the user's realme hardware. M009/M010 Windows runtime acceptance remains a blocker. No APK was built or installed during this milestone.

## Research basis

- Android compares an app's `minSdkVersion` API integer with the device API level and blocks installation when the device is lower: https://developer.android.com/guide/topics/manifest/uses-sdk-element
- Android publishes the device's ordered supported ABI set through `Build.SUPPORTED_ABIS`: https://developer.android.com/reference/android/os/Build#SUPPORTED_ABIS
- Android NDK documentation describes how APK native libraries are stored under ABI-named directories and selected at install time: https://developer.android.com/ndk/guides/abis
