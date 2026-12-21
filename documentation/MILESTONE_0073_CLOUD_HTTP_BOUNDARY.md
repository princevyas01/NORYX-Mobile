# M007.3 — Gemini metadata consent and bounded HTTP boundary

**Date:** 2026-12-20  
**Scope:** Optional Gemini API service only. No new Android action or voice authority is introduced.

## Changes

1. `validateKeyAndListModels` now requires a distinct `GeminiValidationConsent`. It validates a bounded request ID and the same two-minute approval window (five seconds of future clock skew), then consumes the namespaced ID from `GeminiConsentReplayRegistry` before the first asynchronous boundary. Settings constructs this consent only after the user accepts the explicit dialog describing that the API key is sent to Google's Models API.
2. API keys are trimmed before secure storage and restricted to 20-512 visible ASCII characters with no embedded whitespace. Credentials remain in the existing secure storage abstraction; no key is logged or put into a URL.
3. Model identifiers are limited to 128 characters and the existing ASCII allowlist before being used in URL construction.
4. Gemini requests now use `http.Client.send` and streamed response processing. The models-list success body is capped at 256 KiB; generation success body at 1 MiB; non-2xx response bodies are drained under a 32 KiB cap. The body reader has an overall deadline and cancels the stream on overflow or timeout.
5. Existing no-fallback, fixed Google HTTPS host, fresh generation consent, pre-dispatch enabled checks and privacy-minimized diagnostics are retained.

## Regression declarations

Eight new Dart tests cover cross-instance validation replay; expired and malformed validation consent; API-key trim/control/length handling; model-ID length; oversized model list; oversized generation response; chunked response overflow without Content-Length; and exclusion of server error bodies from the runtime journal.

## Verification status

- Workspace source-contract checker: **150/150 PASS**.
- Source packager standard-library tests: **7/7 PASS**.
- Python AST/XML/JSON/YAML/import/shell checks: passed at source level.
- Kotlin microphone-service test-facade compile: passed, but this is not Android SDK/AGP compilation.
- Total declared Dart tests: **145, NOT RUN**. Flutter/Dart are unavailable.
- Pub dependency resolution, Dart formatting/analyzer, Android APK build, ADB install and physical realme test: **NOT RUN**.

## Research basis

Google's current Gemini API documentation specifies the `x-goog-api-key` request header and `generateContent` REST request format. The package:http docs describe using a persistent `Client` and `Client.send` for lower-level streamed request/response handling. The implementation continues to use the pinned `http` dependency already declared by this source tree; it does not add dependencies.

- Google Gemini REST authentication and request example: https://ai.google.dev/api/generate-content
- Dart `http` API and `Client.send`: https://pub.dev/documentation/http/latest/http/Client-class.html
- `StreamedResponse`: https://pub.dev/documentation/http/latest/http/StreamedResponse-class.html

The next mandatory product gate is a real Windows Flutter/Pub/Dart/Android build and physical realme acceptance. Source-only checks do not establish compile correctness or runtime behavior.


## M007.3 source archive acceptance

Cumulative package `NORYX_MOBILE_FLUTTER_MILESTONE_0073_CLOUD_HTTP_BOUNDARY.zip` was independently checked and extracted into a fresh directory. The final archive contains 157 entries (156 project files + the internal SHA-256 manifest), 156/156 manifest digests match, ZIP CRC passes, paths are unique and traversal-safe, POSIX executable bits are preserved on `android/gradlew` and `tooling/check_kotlin_service_syntax.sh`, and the detached `.zip.sha256` sidecar matches the archive. The extracted copy passes the workspace source-contract checker **150/150**, packager tests **7/7**, shell syntax, Kotlin test-facade compile, Python AST 3/3, Android XML 7/7, JSON/YAML syntax, and 74/74 relative Dart imports.

This is source-package acceptance only. All 145 Dart tests remain NOT RUN; no Pub resolution, `dart format`, `flutter analyze`, Android APK, ADB installation or physical realme test has been performed.
