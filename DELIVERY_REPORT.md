# NORYX Mobile — M010.1 delivery report

## 1. Project summary

Delivered the cumulative NORYX Mobile Flutter/Android source with M009 build-pipeline tooling, M010 physical realme acceptance tooling and M010.1 pre-install compatibility/timeout hardening.

## 2. M010.1 implementation

- Normalized APK native ABI metadata parsed from `aapt dump badging`.
- Before `adb install`, compare the verified APK minimum API level with the device's numeric Android API level.
- For APKs containing native libraries, compare the APK ABI list with the device's supported ABI list.
- Fail closed before installation when required API/ABI evidence is missing or incompatible.
- Preserve pure managed APK behavior when there is no native ABI metadata.
- Convert native command timeout into a controlled, sanitized error that does not echo argv or ADB serials.
- Added regression coverage for API/minSdk, ABI compatibility, fail-closed install ordering and timeout redaction.

## 3. Technology

- Flutter/Dart application and native Kotlin Android integrations (existing source preserved).
- Python 3 standard-library acceptance tools.
- PowerShell Windows build pipeline.
- Android Build-Tools (`aapt`, `apksigner`, `zipalign`) and ADB are invoked only on the user's Windows build host/device workflow.
- No new runtime dependency was added for M010.1.

## 4. Research basis

- Android `minSdkVersion` is checked against device API level and installation is blocked if the device API is below the declared minimum: https://developer.android.com/guide/topics/manifest/uses-sdk-element
- Android `Build.SUPPORTED_ABIS` exposes the ABIs supported by a device: https://developer.android.com/reference/android/os/Build#SUPPORTED_ABIS
- Android NDK ABI documentation explains ABI-specific native libraries inside APKs and install-time matching: https://developer.android.com/ndk/guides/abis

## 5. Verification actually executed

- M010.1 acceptance-tool tests: 25/25 PASS with synthetic APK metadata and fake ADB/Build-Tools.
- Source packager tests: 7/7 PASS.
- Workspace source-contract checks: 168/168 PASS.
- Python source syntax/AST: PASS.
- Android XML: 7/7 PASS.
- Project JSON: 2/2 PASS.
- Pubspec YAML syntax: PASS.
- Dart relative import paths: 74/74 resolve (path-only; not Dart analysis).
- Shell syntax: PASS.
- Kotlin microphone service/stream sources compile against test-only Android/Flutter facades: PASS.
- Kotlin reminder rule smoke: 9 assertions PASS. The latest full scheduler/lifecycle facade run timed out; previous checkpoint 030 records 52 scheduler/lifecycle assertions passing in the source workspace.
- Fresh extraction and archive integrity results are verified after packaging and recorded in the final handoff.

## 6. Deliverable

`NORYX_MOBILE_FLUTTER_MILESTONE_0101_ACCEPTANCE_HARDENING.zip` contains 181 entries: 180 project files plus the internal SHA-256 manifest. All 180/180 file hashes, ZIP CRC, unique safe paths, executable launcher metadata, detached sidecar SHA-256 and independent fresh extraction passed. The fresh-extracted workspace checker passed 168/168; fresh-extracted acceptance/packager tests passed 25/25 and 7/7. The package excludes `.git`, local credentials, APKs, model weights and generated build/cache outputs.

## 7. Remaining limitations

The current authoring environment lacks Flutter, Dart, Android SDK, Gradle executable, ADB, PowerShell and a physical realme handset. Therefore:

- No genuine Pub dependency resolution or `pubspec.lock`.
- All 156 Dart tests remain NOT RUN.
- Flutter format/analyzer remain NOT RUN.
- Windows PowerShell preflight/build scripts remain NOT RUN.
- No Android Gradle build or APK exists.
- Real APK signature/alignment has not been tested on a generated artifact.
- No real ADB discovery, installation, launch or physical realme regression testing occurred.
- Owner speaker verification, ASR/TTS and production voice commands remain unavailable/disabled.

## 8. Recovery status

- Latest checkpoint: `.agent/checkpoints/checkpoint_031.md`.
- Resume instructions: `.agent/RESUME.md`.
- Git branch: `master`.
- Implementation Git commit: `b85db5a4987ae600fd40892e83fc412b02158589`.
- Additional documentation/recovery commits follow the implementation commit; inspect `git rev-parse HEAD` for the current checkout head.
- Historical Git objects were not present in the imported source ZIP; this is a new local source history.
- Exact next action: run the documented Windows Flutter/Pub/Gradle build acceptance; then perform read-only realme device discovery and explicit install/launch/physical regression tests. Do not start speaker verification until that gate passes.
