# Milestone 003: reproducible Flutter/Android build baseline

## Objective

Establish a reproducible Windows toolchain before attempting native audio, NNAPI/Vulkan or model work. Do not treat an APK build as evidence that voice features work.

## Verified version policy (checked 2026-12-19)

| Tool | Project baseline | Reason |
|---|---|---|
| Flutter | 3.50.1 or later, stable | Flutter's 3.50 Android migration note explicitly recommends 3.50.1 or later to avoid three 3.50.0 Android regressions. |
| Dart | 3.14.0 or later | Flutter 3.50 ships with Dart 3.14. |
| Android Gradle Plugin | 9.3.1 | Flutter 3.50 template default; clears its warning threshold. |
| Gradle | 9.5.0 | Required by AGP 9.3.1. |
| Kotlin Gradle Plugin | 2.4.20 | Flutter 3.50 template default and compatible with the pinned AGP/Gradle combination. |
| JDK | 17 or later; bytecode target 17 | Flutter 3.50 Android minimum is JDK 17. |
| Android SDK platform | 36 | Compile SDK 36 is needed for Android 16 API access. |
| Android Build-Tools | 36.0.0 | The preflight checks the required `aapt`, `apksigner` and `zipalign` binaries, not merely that some Build-Tools folder exists. |
| Android NDK | 27.0.12077973 | Pinned by `android/app/build.gradle.kts`; the declared GGUF plugin documents NDK r27+ for 16 KB page-size support. |
| Android target SDK | 35 (deliberate temporary setting) | Initial deployment is direct APK sideloading. Target API 36 is a separate behavior opt-in and must be tested on the realme handset before changing. New Google Play apps/updates have required API 36 since 31 August 2026. |

The exact Gradle/AGP/KGP versions in the project are not guesses: Flutter 3.50's official migration guide lists AGP 9.3.1, Gradle 9.5.0 and KGP 2.4.20 as template defaults. AGP 9.3.1 requires Gradle 9.5.0 or later. Kotlin's compatibility table lists KGP 2.4.20-2.4.21 as fully supported through AGP 9.3.1 and Gradle 9.7.0. The Gradle 9.5.0 binary distribution SHA-256 in the project matches Gradle's official release checksum. The pinned combination remains subject to a real build, not just version-table inspection.

### Why target SDK is still 35

The source project compiles against API 36, but `targetSdk` remains 35 for the first direct-sideload validation pass. This avoids opting into Android 16 target-specific behavior changes before the Flutter UI, AccessibilityService, notification flow and future microphone foreground service are exercised on the actual phone. This is not a Google Play release configuration: new Play apps and updates have required API 36 or higher since 31 August 2026. Before Play distribution, migrate `targetSdk` to 36 and run Android 16 compatibility tests. A side-loaded APK can be tested at the existing setting while this work is pending.

## Commands

Run in PowerShell from the project root:

```powershell
.\tooling\verify_build_environment.ps1
python .\tooling\verify_workspace.py
flutter doctor -v
flutter pub get
dart format .
flutter analyze
flutter test --reporter expanded
flutter build apk --debug
```

The full project sequence is automated by (the script first requires a passing preflight and checks that Pub generated `pubspec.lock`):

```powershell
.\tooling\verify_and_build.ps1
```

The script must stop at the first real failure and leave its report in `test-artifacts/BUILD_REPORT.md`. It does not require ADB and does not install or launch the application. After the APK is built, `tooling/acceptance_tools.py verify-apk` checks package identity, min/target SDK, signature, ZIP alignment and SHA-256. Do not fabricate a `pubspec.lock`; `flutter pub get` must generate it from the actual current Pub solver and registry. Commit the generated lockfile after reviewing the resolved graph and third-party notices.

## Current execution result

The Linux execution container used for this milestone has Java 21.0.12 and Python 3.13.5, but does not contain Flutter, Dart, Android SDK, ADB, Gradle or PowerShell. Direct DNS probes to the official Flutter, Android and Maven distribution hosts failed with `Could not resolve host`. Therefore:

- `python tooling/verify_workspace.py`: PASS (23/23 in the source baseline; milestone 003 adds further static checks).
- `flutter pub get`: NOT RUN.
- `dart format`: NOT RUN.
- `flutter analyze`: NOT RUN.
- `flutter test`: NOT RUN.
- `flutter build apk --debug`: NOT RUN.
- `pubspec.lock`: NOT generated.
- APK: NOT created.

This is an environment blocker, not a successful build baseline. Re-run the commands on the owner's Windows 11 machine. The current preflight also checks that Flutter is on the stable channel, Flutter itself recognizes the Android toolchain, the JDK selected by Flutter is 17+, and Build-Tools 36.0.0 contains `aapt.exe`, `apksigner.bat` and `zipalign.exe`.

## Build acceptance criteria

Milestone 003 can be marked build-verified only when all of these have captured output:

1. Flutter/Dart versions meet `pubspec.yaml` constraints.
2. `flutter doctor -v` shows a working Android toolchain and accepted SDK licenses.
3. `flutter pub get` succeeds and creates `pubspec.lock`.
4. `dart format --output=none --set-exit-if-changed .` passes after formatting.
5. `flutter analyze` completes without errors; every warning is reviewed.
6. `flutter test` passes all tests, including Gemini and model-import regression tests.
7. `flutter build apk --debug` produces `build/app/outputs/flutter-apk/app-debug.apk`.
8. APK package identity is verified as `com.noryx.mobile`.
9. APK SHA-256 is recorded.

No runtime or phone behavior is inferred from compile success.

## AGP 9 compatibility bridge

The current Android module applies the Kotlin Gradle Plugin and still uses the legacy Android DSL. `android/gradle.properties` explicitly sets `android.builtInKotlin=false` and `android.newDsl=false`, matching Flutter 3.50's compatibility bridge for existing projects and making the settings available to direct Gradle invocations. KGP application is deprecated on AGP 9. Do not remove these flags or migrate to AGP built-in Kotlin/new DSL until the app and every resolved Android plugin are verified against that mode. After `flutter pub get`, inspect the exact transitive plugin graph and test both configuration and release builds before migration.

Battery and thermal `dumpsys` captures are optional diagnostics in the separate device-acceptance runner. Their absence on an OEM firmware must not invalidate a successful APK build; the device-discovery report records missing diagnostics explicitly.

## M009/M010 separation of build and device actions

- Run `tooling\verify_build_environment.ps1` and `tooling\verify_and_build.ps1` for build-only work. Python 3.10+ is required for artifact checks. ADB is optional for this phase.
- Read-only realme discovery: `python tooling/acceptance_tools.py device --output-dir test-artifacts/device`.
- Explicitly opt in to install and launch only after verifying the APK: `python tooling/acceptance_tools.py device --apk build/app/outputs/flutter-apk/app-debug.apk --sdk-root <ANDROID_SDK_ROOT> --install --launch`.
- The source-tool tests use synthetic APK ZIP content and mocked aapt/apksigner/zipalign/ADB responses. Passing them is not a real Android build or physical-phone acceptance.
