# Checkpoint 025 — M007.3 Gemini metadata consent and bounded HTTP boundary

**Date:** 2026-12-20  
**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Source baseline:** accepted M007.1/M007.2 source checkpoint chain, recovered local Git repo  
**Status:** M007.3 implementation and cumulative source archive clean-extraction acceptance complete. Flutter/Dart, Android SDK and physical-device verification remain NOT RUN.

## Implementation

1. Added `GeminiValidationConsent`, separate from `CloudConsentGrant`. The Models API key-validation method requires the object; Settings creates one only after the confirmation dialog is accepted.
2. Validation IDs have a bounded ASCII grammar and are namespaced before consumption in the app-wide 512-entry replay registry. The two-minute approval lifetime and five-second future clock skew apply. Consumption occurs before the first `await`.
3. API keys are trimmed before secure storage, restricted to 20-512 visible ASCII characters and rejected if containing whitespace or non-ASCII/control characters.
4. Selected Gemini model IDs are limited to 128 characters before URL construction.
5. Replaced buffered high-level HTTP calls with `Client.send` and streamed response handling. Models API responses are capped at 256 KiB; generation responses at 1 MiB; error bodies are only drained under a 32 KiB cap. Body reads enforce 20s/60s overall deadlines and cancel the stream on overflow/timeout.
6. The fixed HTTPS host, `x-goog-api-key` header, disabled-by-default setting, per-task generation consent and no automatic fallback remain unchanged.

## Tests added

Eight Dart test declarations added:
- Metadata validation consent is one-use across separate service objects.
- Expired or malformed metadata validation consent blocks HTTP.
- API keys trim and reject control characters/overlong values.
- Model IDs cannot exceed 128 characters.
- Oversized Models API responses are rejected.
- Oversized generation responses are rejected.
- Chunked response overflow is rejected even when the server omits Content-Length.
- Server error bodies are not copied into local journal diagnostics.

Total declared Dart test inventory: **145**, all **NOT RUN**.

## Source-only verification

- Workspace checker: **150/150 PASS**.
- Source packager test suite: **7/7 PASS**.
- Python syntax: 3/3 tooling scripts parse.
- Android XML: 7/7 parse.
- JSON state/manifests: parse.
- Pubspec/analysis YAML: syntax parse only, no dependency resolution.
- Relative Dart imports: 74/74 resolve.
- Shell syntax: `android/gradlew` and `tooling/check_kotlin_service_syntax.sh` pass `sh -n`.
- Kotlin microphone service/stream compile against test-only Android/Flutter facades: PASS. This does not validate Android SDK signatures, AGP, plugins or device runtime.
- `git diff --check`: PASS before final docs/package update.
- Dart tests, `dart format`, `flutter analyze`, Pub resolution, Android APK, ADB and handset tests: NOT RUN.



## M007.3 source archive acceptance

Cumulative package `NORYX_MOBILE_FLUTTER_MILESTONE_0073_CLOUD_HTTP_BOUNDARY.zip` was independently checked and extracted into a fresh directory. The final archive contains 157 entries (156 project files + the internal SHA-256 manifest), 156/156 manifest digests match, ZIP CRC passes, paths are unique and traversal-safe, POSIX executable bits are preserved on `android/gradlew` and `tooling/check_kotlin_service_syntax.sh`, and the detached `.zip.sha256` sidecar matches the archive. The extracted copy passes the workspace source-contract checker **150/150**, packager tests **7/7**, shell syntax, Kotlin test-facade compile, Python AST 3/3, Android XML 7/7, JSON/YAML syntax, and 74/74 relative Dart imports.

This is source-package acceptance only. All 145 Dart tests remain NOT RUN; no Pub resolution, `dart format`, `flutter analyze`, Android APK, ADB installation or physical realme test has been performed.

## Limitations

Flutter, Dart, Android SDK/`android.jar`, Gradle executable, ADB, PowerShell and physical realme handset are absent in this environment. No APK exists. The 145 Dart test declarations must be executed on the user's Windows host before product acceptance. Production voice command execution remains disabled.

## Exact next action

Stop source-only work and run `tooling\verify_build_environment.ps1`, discover/authorize the realme via ADB, execute the Flutter/Pub/analyzer/test/build script, install the APK and run physical device regression acceptance. Do not start owner speaker-verification integration before that gate passes.
