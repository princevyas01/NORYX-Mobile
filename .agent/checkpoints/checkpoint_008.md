# Checkpoint 008: deeper review of Milestones 003-004

Date: 2026-12-19

## Current stage

Build baseline and physical realme discovery tooling were reviewed in depth and hardened. Source-only verification passes. Actual host/device execution remains blocked.

## Completed this checkpoint

- Validated Flutter 3.50 Android baseline against official Flutter docs: Flutter >=3.50.1, Dart >=3.14, AGP9.3.1, Gradle9.5.0, KGP2.4.20, JDK17.
- Confirmed Gradle 9.5.0 binary SHA-256 with official checksum publication.
- Reviewed `llama_flutter_android 0.2.6` requirements and publisher state; treat as provisional and arm64/device dependent.
- Explicitly documented compile SDK36 vs temporary target SDK35 and Google Play API36 gate.
- Preflight now checks Flutter stable, Android toolchain readiness, Flutter-selected JDK, Build-Tools36.0.0, platform/command-line tools and NDK.
- Build pipeline now gates on environment preflight and Pub-generated `pubspec.lock`.
- Device script now requires USB transport, recognizes realme via manufacturer/brand/RMX model, supports comma-separated CPU IDs, gathers GPU hints and warns that NNAPI API is deprecated.
- Added `documentation/MILESTONE_003_004_REVIEW.md` and refreshed recovery state.

## Verification

- `python tooling/verify_workspace.py`: 31/31 PASS.
- `sh -n android/gradlew`: PASS.
- `git diff --check`: PASS before commit.
- Gradle checksum official match: PASS.
- ZIP packaging integrity will be checked after final archive.
- PowerShell scripts: NOT PARSED/NOT RUN (PowerShell absent).
- Flutter/Pub/Dart/Gradle/APK: NOT RUN (toolchain absent).
- ADB/device report: NOT RUN (ADB and realme phone absent).

## Remaining tasks

1. Run Windows preflight and accept Android licenses if requested.
2. Run USB realme device discovery.
3. Run `verify_and_build.ps1`, generate lockfile, analyze/test/build APK.
4. Install and inspect launch/logcat on real device.
5. Start model benchmarking only after device hardware evidence.

No APK or physical device test is claimed.
