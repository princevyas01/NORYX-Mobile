# Checkpoint 030 — M009/M010 operational acceptance tooling

**Date:** 2026-12-20
**Project:** NORYX Mobile (`com.noryx.mobile`)
**Branch:** `master`
**Imported baseline commit:** `dd43068` (`Import accepted M008.1 source baseline`)
**M009/M010 implementation commit:** `f41a4cd38c3cf86147705359d3ac9d1428923d6b`
**Checkpoint status:** Source implementation and deterministic tooling tests complete; Flutter/Android build and real-device acceptance blocked by missing host tools/device.

## Milestone scope

### M009 — Windows Flutter build pipeline and APK verification

- Made `tooling/verify_and_build.ps1` a build-only pipeline. It no longer queries ADB or installs/launches on a connected phone.
- Pipeline runs pinned environment preflight, Flutter diagnostics, Pub dependency resolution and a required `pubspec.lock` check, Dart formatting, analysis, the full declared Dart test suite, debug APK compilation and APK verification.
- `tooling/verify_build_environment.ps1` now checks Python 3.10+ for the standalone verifier and treats ADB/Platform-Tools as optional unless `-RequireAdb` is explicitly passed.
- Added `tooling/acceptance_tools.py verify-apk` to inspect APK ZIP CRC, manifest/DEX presence, application ID, minSdk/targetSdk, signature verification, zip alignment and SHA-256.
- The build script writes an APK verification report and detached checksum after a successful real build.

### M010 — realme device acceptance runner

- Added `tooling/acceptance_tools.py device`, read-only by default.
- Requires exactly one authorized USB ADB device or exact `--serial`; rejects network ADB, emulator, ambiguous selection and non-realme devices.
- Captures device properties, ABI, memory, storage, battery, thermal, CPU and GPU hint snapshots; ADB serial is omitted from persisted reports.
- `--install` is explicit and re-verifies the APK before `adb install -r`.
- `--launch` is separately explicit and requires `pm path com.noryx.mobile` to confirm installation before launch.
- No uninstall, app-data clear, settings mutation, permission grant, call, message, email or stress test path is implemented.

## Files created/modified

Created:
- `tooling/acceptance_tools.py`
- `tooling/test_acceptance_tools.py`
- `documentation/MILESTONE_009_BUILD_PIPELINE.md`
- `documentation/MILESTONE_010_DEVICE_ACCEPTANCE.md`

Modified:
- `tooling/verify_and_build.ps1`
- `tooling/verify_build_environment.ps1`
- `tooling/verify_workspace.py`
- `documentation/BUILD_BASELINE.md`
- `documentation/DEVICE_TEST_PLAN.md`
- `README.md`
- `.agent/STATE.md`, `.agent/MASTER_PLAN.md`, `.agent/TASK_TRACKER.md`, `.agent/RESUME.md`, `.agent/WORKLOG.md`, `.agent/DECISIONS.md`, `.agent/TEST_REPORT.md`, `.agent/BUILD_STATE.json`, `.agent/recovery/LAST_KNOWN_GOOD.md`
- Root status/log/test/delivery mirrors and `BUILD_STATE.json`

## Verification

Final source-only checks for this checkpoint:
- Workspace source-contract checker: 166/166 PASS.
- Acceptance-tool unit tests: 17/17 PASS, fake Android Build-Tools and ADB only.
- Source packager tests: 7/7 PASS.
- Python AST: 5/5 PASS; YAML syntax PASS; CLI help invocations PASS.
- Android XML: 7/7 PASS; project JSON: 2/2 PASS; relative Dart imports: 74/74 resolved.
- Shell syntax: PASS; Kotlin microphone service facade compile: PASS; Kotlin reminder harness: 9 policy + 52 lifecycle assertions PASS.
- `git diff --check`: PASS.
- Implementation commit: `f41a4cd38c3cf86147705359d3ac9d1428923d6b` on `master`; recovery metadata refresh is committed separately.
- Archive/fresh-extraction acceptance is added after packaging and recorded in this checkpoint's final archive section.

The 156 Dart tests are declared but NOT RUN. No Pub resolution or lockfile was created. PowerShell scripts were not parsed/executed in this environment. No Android SDK/Gradle build, APK signature/alignment test on a real APK, ADB session, installation or physical realme test occurred.

## Environment evidence and blockers

Tool probes confirmed `flutter`, `dart`, `adb`, `gradle`, `powershell` and `pwsh` are not on PATH; no Android SDK directories were found. Java, Kotlin, Python and Git are present. DNS lookup for `storage.googleapis.com` failed, preventing downloading missing toolchains. No physical phone is attached.

## Safety state

Production voice commands remain disabled. No owner speaker-verification model/enrollment path exists. KWS remains a manually armed diagnostic only. Gemini remains disabled by default with per-task consent. Calls remain confirmation-first `ACTION_DIAL`.

## Exact next action

On Windows, run `tooling\\verify_build_environment.ps1`, resolve documented prerequisites, run `tooling\\verify_and_build.ps1` and record Pub lockfile, format/analyzer, all 156 Dart tests, Gradle APK build, APK verification and checksum. Then run read-only M010 discovery on the authorized USB realme phone. Only after reviewing the reports use explicit `--install` and `--launch`, then exercise M006/M007/M008.1 physical scenarios including reminder reboot/force-stop/Doze/notification behavior.


## Final cumulative source archive (added after M009/M010 tests)

`NORYX_MOBILE_FLUTTER_MILESTONES_009_010_SOURCE.zip` contains 179 entries (178 project files + `SOURCE_ARCHIVE_MANIFEST.sha256`). All 178 internal SHA-256 entries, ZIP CRC, unique safe paths, executable metadata, detached sidecar digest and fresh extraction passed. Fresh extracted workspace checker: 166/166; acceptance tests: 17/17; source packager tests: 7/7. Kotlin service facade compilation passed from fresh extraction. The fresh-extraction reminder harness passed its 9 policy assertions but its second/lifecycle compile timed out; the complete 9 policy + 52 lifecycle harness passed from the source workspace. The archive excludes `.git`, generated caches, secrets, APKs and model weights.
