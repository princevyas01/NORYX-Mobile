# Checkpoint 009: deeper Milestone 003-004 review corrections

Date: 2026-12-19
Scope: build baseline / device discovery only.

## Source changes
- Added explicit `android.builtInKotlin=false` and `android.newDsl=false` to `android/gradle.properties` for the current KGP + legacy DSL configuration under AGP 9.
- Extended the Windows preflight and dependency-free static checker to assert those flags.
- Made battery and thermal `dumpsys` captures optional during build/install; optional OEM diagnostic failure no longer aborts the APK pipeline.
- Hardened executable path retrieval in the preflight.
- Expanded the static checker to 33 checks and refreshed delivery/test/recovery documentation.

## Verification
- `python tooling/verify_workspace.py`: 33/33 PASS.
- `sh -n android/gradlew`: PASS.
- `git diff --check`: PASS.
- Flutter/PowerShell/Gradle/ADB commands NOT RUN: executables absent.
- No Pub lockfile, APK or physical device report.

## Important decisions
- `targetSdk=35` remains temporary for direct APK validation; API 36 is required for new Play submissions since 2026-08-31.
- KGP 2.4.20 remains pinned as a Flutter 3.50 template version but application of KGP is deprecated on AGP 9. Do not migrate to AGP built-in Kotlin/new DSL until the entire plugin graph and both build types are tested.
- Custom Gradle bootstrap is checksum-verified but not a standard Gradle Wrapper JAR.

## Exact next action
Run the Windows preflight, collect the USB realme report, then run the build workflow. Repair actual failures in order. Never infer model selection from generic GPU/system-feature hints.


## Git checkpoints
- Reviewed implementation commit: `4bd64ed31d276361e5476149184234d60dbcc48d`.
- Recovery documentation checkpoint: `1ff8ab6b450e603fc28dfb4eb06aaf8b33d93b2f`.
- Source ZIP deliberately excludes `.git`; retain these references as provenance, then inspect `git status` and `git log` in the working tree before resuming.
