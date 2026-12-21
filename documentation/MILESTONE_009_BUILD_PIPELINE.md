# M009 — Build pipeline and APK artifact verification

**Status:** Build-pipeline source tooling implemented and locally unit-tested. Flutter/Pub/Android compilation remains unverified because this authoring environment has no Flutter, Dart, Android SDK, Gradle or PowerShell and cannot resolve the required download hosts.

## Scope

M009 separates the host-side Flutter/Android build from physical-device installation and adds an independent APK artifact gate.

### Build-only pipeline

`tooling/verify_and_build.ps1` now:

1. Runs the pinned Windows Flutter/Android environment preflight.
2. Runs `flutter doctor -v`.
3. Runs `flutter pub get` and requires a real generated `pubspec.lock`.
4. Formats Dart, runs `flutter analyze`, and executes the full declared Dart test suite.
5. Builds the debug APK.
6. Invokes `tooling/acceptance_tools.py verify-apk` to check the resulting artifact.
7. Writes `app-debug.apk.sha256` and reports the build result.

It no longer queries ADB or silently installs/launches an app. A build must not require a connected phone.

### APK artifact gate

The verifier uses Android Build-Tools `aapt`, `apksigner` and `zipalign` and checks:

- APK file exists and is not implausibly small.
- ZIP CRCs pass, `AndroidManifest.xml` and DEX bytecode exist.
- Package identity is exactly `com.noryx.mobile`.
- `minSdk` is 26 and `targetSdk` is 35 for this direct-sideload validation profile.
- APK signature verification succeeds.
- ZIP alignment verification succeeds.
- SHA-256 is calculated and included in `test-artifacts/APK_VERIFICATION.md`.

A passing artifact check does not establish application runtime behavior.

### Toolchain preflight changes

- Python 3.10+ is required for the dependency-free APK audit tool.
- ADB and Android Platform-Tools are optional for build-only preflight.
- Flutter 3.50.1+, Dart 3.14+, JDK 17+, Android SDK Platform 36, Build-Tools 36.0.0 and NDK 27.0.12077973 remain the pinned build prerequisites.

## Verification performed here

- `python3 -B tooling/verify_workspace.py`: final result recorded in checkpoint 030 / `TEST_RESULTS.md`.
- `python3 -B -m unittest tooling.test_acceptance_tools -v`: 17/17 PASS using synthetic APK ZIP files and deterministic mocked tool output.
- `python3 -B -m unittest tooling.test_package_source -v`: 7/7 PASS.
- Python source compilation of the new tools: PASS.

Not run: PowerShell parsing/execution, Flutter Pub resolution, Dart format/analyze/tests, actual Android Build-Tools invocation, Gradle build, APK creation or APK signature/alignment check on a real artifact.

## Acceptance remaining

On the Windows build host, run `tooling/verify_build_environment.ps1` and `tooling/verify_and_build.ps1`. Review the generated `pubspec.lock`, resolved plugin AAR/native libraries and third-party licensing notices. A source-only unit test is not a substitute for the real Flutter/Gradle pipeline.
