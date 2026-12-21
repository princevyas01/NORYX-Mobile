# Checkpoint 007: Milestones 003-004 source preparation

- Date: 2026-12-19.
- Input snapshot: `NORYX_MOBILE_FLUTTER_MILESTONE_002_SOURCE.zip`.
- Package: `com.noryx.mobile`.
- Stage: build and device discovery preflight implemented; actual toolchain and physical handset validation blocked.

## Changed

- `pubspec.yaml`: Dart minimum `>=3.14.0`, Flutter minimum `>=3.50.1`.
- Added `tooling/verify_build_environment.ps1`.
- Added `tooling/collect_device_report.ps1`.
- Added `documentation/BUILD_BASELINE.md` and `documentation/DEVICE_DISCOVERY.md`.
- Updated README, master plan, task tracker, current state and mirrored project reports.
- Extended `tooling/verify_workspace.py` from 23 to 28 source-structure checks.

## Why

Current Flutter 3.50 documentation says Flutter 3.50.1 or later should be used because 3.50.0 had three Android build regressions. Flutter 3.50 template defaults match the retained AGP 9.3.1, Gradle 9.5.0 and KGP 2.4.20 versions; JDK17 is the minimum build requirement.

## Test evidence

- `python tooling/verify_workspace.py`: 28/28 PASS.
- Android XML parse: 7 files PASS.
- Project JSON/YAML parse: PASS.
- Relative Dart imports: 52 resolved.
- `sh -n android/gradlew`: PASS.
- `git diff --check`: run before final commit.
- Flutter/Dart/PowerShell/Android SDK/ADB are not installed here.
- DNS to Flutter, Google Android SDK and Maven hosts failed.
- No `pubspec.lock`, APK or realme report exists.

## Exact next action

Run the PowerShell preflight on Windows; connect the physical realme handset by USB with debugging authorization; run the device discovery script; then run the full build script and record actual build/test results. No model stack should be selected before the handset report is inspected.
