# NORYX Mobile: deeper engineering review of Milestones 003 and 004

Review date: 2026-12-19  
Scope: Flutter/Android build baseline (Milestone 003) and physical realme device discovery (Milestone 004).  
Source: the actual `NORYX_MOBILE_FLUTTER_MILESTONE_003_004` workspace, not the previous response text.

## Executive result

The two milestones are prerequisite tooling milestones, not completed application build/device-validation milestones.

- The Flutter/Android version choices are supported by current official compatibility documentation.
- The Gradle 9.5.0 SHA-256 in the project matches Gradle's official checksum.
- The custom Gradle bootstrap is explicitly non-standard; it is checksum-pinned, but no official wrapper JAR is included.
- The Windows preflight and device scripts exist. This review tightened their gates and hardware reporting.
- No Windows PowerShell interpreter, Flutter/Dart SDK, Android SDK, ADB, Gradle or physical realme phone is available in this execution environment. Therefore the PowerShell scripts have not been parsed or executed here, the Pub solver has not run, and no APK/device report has been produced.

## Milestone 003: build baseline

### Version compatibility findings

| Item | Project pin | Finding |
|---|---:|---|
| Flutter | >= 3.50.1 stable | Appropriate minimum. Flutter 3.50.0 had Android build regressions; Flutter's guidance says use 3.50.1 or later. |
| Dart | >= 3.14.0 | Matches the Dart version shipped with Flutter 3.50. |
| Android Gradle Plugin | 9.3.1 | Flutter 3.50 template default. |
| Gradle | 9.5.0 | Minimum Gradle for AGP 9.3.x. |
| Kotlin Gradle Plugin | 2.4.20 | Flutter 3.50 template default and above the minimum. KGP use is deprecated on AGP 9; the project explicitly retains Flutter's legacy compatibility bridge until the app and all Android plugins are migrated and verified. |
| JDK | >= 17, bytecode target 17 | Compatible with Flutter/AGP baseline. The preflight now checks the Java version reported by Flutter itself, not just `java` on PATH. |
| compileSdk | 36 | Android 16 API compilation baseline. |
| targetSdk | 35 | Deliberate temporary setting for direct sideload validation, not Google Play release-ready. |
| minSdk | 26 | Required by the currently declared `llama_flutter_android` package. |
| NDK | 27.0.12077973 | Meets that package's documented NDK r27+ requirement. |
| Build-Tools | 36.0.0 | Preflight checks the required `aapt`, `apksigner` and `zipalign` binaries. |

### Why targetSdk remains 35

The stated first deployment route is a directly installed APK, not Google Play. `compileSdk=36` exposes Android 16 APIs while `targetSdk=35` avoids opting into all Android 16 target-specific behavior changes before the realme UI, accessibility, notification and later foreground-microphone behavior is tested. This is a temporary validation choice, not a claim of Play readiness. As of 2026-08-31, new Google Play apps and updates must target API 36 or higher. Before Play distribution, change target SDK to 36 and run Android 16 compatibility tests.

### Build pipeline changes

- The build script now runs the Windows preflight as a mandatory first gate.
- The preflight checks Flutter stable channel, Flutter >=3.50.1, Dart >=3.14, Android toolchain readiness in `flutter doctor -v`, the JDK Flutter actually selected, API 36, Build-Tools 36.0.0, Platform-Tools, Command-line Tools and the pinned NDK.
- The build script stops if `flutter pub get` does not create `pubspec.lock`; a fabricated lockfile is forbidden.
- Optional battery/thermal `dumpsys` captures no longer abort an otherwise successful build/install path if an OEM build does not expose those diagnostic services.
- The install phase still proceeds only when exactly one authorized USB ADB device is visible and that device can be identified as realme.
- The build report says the app launch command was sent, not that the UI or all runtime features worked.

### AGP 9 compatibility bridge

The app currently applies `org.jetbrains.kotlin.android` and uses the legacy Android Gradle DSL. Flutter 3.50's AGP 9 compatibility notes explain that AGP 9 enables built-in Kotlin/new DSL by default, but Flutter writes `android.builtInKotlin=false` and `android.newDsl=false` for compatibility with existing plugin and app build scripts. Those properties are now explicit in `android/gradle.properties`. This is a transitional configuration, not the final migration target. Flutter deprecates applying KGP on AGP 9; migrate only after checking every Android plugin's built-in Kotlin/new-DSL compatibility, then run the full Android build and tests. Direct Gradle invocations do not receive Flutter's automatic property injection, which is why the settings are checked into the project.

### Gradle launcher finding

`android/gradlew` and `android/gradlew.bat` are custom checksum-verifying launchers. The standard `gradle-wrapper.jar` is absent. The launchers fetch Gradle 9.5.0 over HTTPS and compare the downloaded binary distribution to the official SHA-256 before running it. This is safer than an unverified download, but it is not the standard Gradle Wrapper implementation. The project records this accurately. The Gradle version, URL and checksum should remain synchronized; the static checker verifies the checked-in SHA consistency. A future normal Windows build should confirm Android Studio and Flutter can invoke this bootstrap successfully.

### Dependency risk

`llama_flutter_android 0.2.6` documents Android API 26+, NDK r27+, ARM64 optimization, Vulkan support and a GPU detection method. Pub.dev marks its publisher as unverified and the package describes itself as a development release. It is not yet accepted as a production inference dependency. Its exact source, build against AGP 9.3.1, native `.so` ABI and device inference behavior remain build/runtime gates. No model weights are bundled and no model is declared runtime verified.

## Milestone 004: physical realme discovery

### Script hardening

- Requires exactly one authorized ADB target unless the user supplies `-Serial`.
- Requires the selected transport to identify as USB; network ADB is not accepted for this milestone.
- Rejects emulator indicators.
- Identifies realme through manufacturer, brand or the common `RMX` model prefix to avoid a false negative when OEM properties differ.
- Omits the ADB serial from the saved report.
- Parses CPU present lists containing both ranges and comma-separated core IDs.
- Captures selected OpenGL ES, EGL, Vulkan and OEM GPU properties in addition to SurfaceFlinger output and system features.
- Keeps device discovery read-only: no APK installation, setting change, call, stress test or microphone test.

### Interpretation limits

- `/proc/meminfo` `MemTotal` is kernel-visible memory, not necessarily identical to the marketed installed-RAM figure because reserved regions can be excluded. Virtual RAM expansion is not used.
- `MemAvailable` is a momentary snapshot, not a stable model budget.
- GPU properties and Android feature flags are hints only. They do not prove that an inference provider works, covers the model's operators, or delivers useful throughput.
- NNAPI's Android NDK API was deprecated in Android 15. Do not pick NNAPI as the future default merely because the phone exposes a neural-network service. Validate the exact supported runtime/delegate. The current llama plugin documents Vulkan support, but only device benchmarking can determine whether Vulkan is usable and faster on the target realme phone.
- Battery and thermal dumps are point-in-time diagnostics. They do not certify battery health or sustained thermal performance.
- SoC/GPU identity properties may be absent or inconsistent across OEM firmware; cross-check the device model/codename with official realme specifications.

### What Milestone 004 does not do

It does not measure tokens/second, model load time, peak native RSS, Vulkan correctness, sustained thermal throttling, battery drain, microphone capture stability or background-service reliability. Those are later controlled device tests after a debug build is installed.

## Verification performed in this environment

| Check | Result | Meaning |
|---|---|---|
| Static workspace checker | 33/33 PASS | Structural assertions only. |
| Android XML parsing | 7/7 PASS | XML is well-formed. |
| JSON parsing | PASS | State/config JSON parses. |
| Relative Dart imports | 52 resolved | Path existence, not Dart type checking. |
| `sh -n android/gradlew` | PASS | Unix bootstrap shell syntax only. |
| `git diff --check` | PASS | No whitespace errors. |
| Gradle checksum | PASS | Matches Gradle's published 9.5.0 binary ZIP checksum. |
| PowerShell parse/execute | NOT RUN | Neither `powershell` nor `pwsh` is installed. |
| `flutter pub get` | NOT RUN | Flutter SDK unavailable; no `pubspec.lock`. |
| Dart format/analyze/tests | NOT RUN | Dart/Flutter unavailable. |
| Gradle/APK build | NOT RUN | Android SDK/Gradle/Flutter unavailable. |
| ADB discovery | NOT RUN | ADB and realme phone unavailable. |

## Remaining gates, in order

1. Run `tooling\verify_build_environment.ps1` on Windows 11 and fix every failed row. If the Flutter doctor Android toolchain says SDK licenses are not accepted, run `flutter doctor --android-licenses`, then rerun preflight.
2. Connect the realme phone by USB, unlock it, enable USB debugging and accept the ADB RSA prompt.
3. Run `tooling\collect_device_report.ps1`; inspect the report and raw captures. Do not send ADB serials or unrelated personal data.
4. Run `tooling\verify_and_build.ps1`. Resolve the first actual Pub, analyzer, test or Gradle failure. Commit the generated `pubspec.lock` after reviewing versions and notices.
5. Verify APK package identity, install, first launch and crash logs.
6. Only then choose local model assets and benchmark CPU/Vulkan based on actual hardware.

## Final status

Milestone 003: build baseline source and preflight are prepared; actual build is blocked/unverified.  
Milestone 004: read-only discovery tooling is prepared; actual realme hardware is unknown until the user runs it.  
No APK, phone report, model sizing recommendation or physical test result is claimed.
