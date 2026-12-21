# M007.4 — Cancellable Gemini HTTP boundary

## Scope

M007.4 hardens the optional Gemini network boundary after M007.3 introduced request consent, response-size limits and streaming reads.

## Changes

- Both the metadata-only Models API request and generation request now use `http.AbortableRequest`.
- Redirect following is disabled. A 3xx response is treated as an unsuccessful request and is never followed to another URL.
- One deadline covers the request-header wait and the complete response-body read/drain, rather than giving the header phase and body phase separate full timeout windows.
- The request abort trigger is completed after timeout, a response-size violation, stream-processing errors, or other failure while the request is active. The standard native `package:http` IOClient supports abortable requests; arbitrary injected clients are not assumed to implement native cancellation.
- Existing success body limits remain 256 KiB for the Models API and 1 MiB for generation. Non-success response bodies remain discard-only and capped at 32 KiB.
- Added regressions that inspect both validation and generation request objects, assert fixed-host requests do not follow redirects, and assert an oversized streamed response triggers the request abort signal.

## Verification

- Workspace source-contract assertions: pending final run.
- Python source packager unit tests: pending final run.
- Dart declarations: 147 total, including two M007.4 tests. They are NOT RUN because Flutter and Dart are absent from this environment.
- `dart format`, `flutter analyze`, Pub resolution, Android Gradle build, APK, ADB and physical realme testing remain NOT RUN.

## Technical basis

The project pins `package:http: ^1.6.0`. The official `http` 1.6.0 API documents `AbortableRequest` and the `abortTrigger` mechanism. Supported native clients include `IOClient`; the package docs explain that aborting a request before headers arrive raises `RequestAbortedException`, and aborting during body consumption terminates the stream. See `.agent/RESEARCH.md` for source links.

Dart's `HttpClientRequest.followRedirects` defaults to true. The Gemini service now explicitly sets the higher-level `BaseRequest.followRedirects` flag to false, preventing an API-key-bearing request from being transparently replayed to a redirect destination.

## Status

Source implementation only. Keep Gemini optional and disabled by default. The next mandatory acceptance remains on the user's Windows host with Flutter/Dart/Android SDK and the authorized physical realme phone. Do not treat static source checks as a substitute for Dart or Android compilation.
