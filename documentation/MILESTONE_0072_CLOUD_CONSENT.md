# M007.2 — Gemini cloud-consent boundedness and privacy

**Status:** Source implementation complete; source-only checks run. Flutter/Dart execution and Android/device acceptance are not verified.

## Contract

Gemini remains disabled by default. Model generation is still permitted only through the UI's explicit per-task consent flow. This hardening does not add fallback, background cloud calls, new network clients, or any new Android action capability.

Before any asynchronous storage or network operation, `GeminiService.generate` validates and consumes the supplied grant:

- Task IDs must match the bounded ASCII identifier grammar and be 1–128 characters.
- The exact text must be non-empty and at most 64 KiB in UTF-8 encoding.
- The explanatory consent reason must be non-empty and at most 240 characters.
- Approval must be no older than two minutes and no more than five seconds in the future.
- The consumed-ID registry retains at most 512 live task IDs. Expired entries are pruned. Saturation rejects new requests instead of evicting a still-valid consumed identifier.
- The grant is consumed before the first `await`, so concurrent attempts cannot both pass the in-memory one-use check across all default GeminiService instances in the app process (which operate on the same Dart isolate).

The expiry record extends through the normal two-minute grant lifetime plus the maximum five-second future approval skew. This avoids prematurely pruning an ID that was accepted at the edge of the permitted future clock skew.

## Diagnostic privacy

Gemini journal events no longer persist user-controlled task IDs, free-form consent reasons, or prompt text. Approval events retain only the configured model identifier and prompt byte count. Success/failure events retain output length or HTTP status only. API keys remain redacted.

The journal itself remains app-private bounded JSONL, not encrypted or tamper-proof audit storage.

## Test coverage declared

Six tests in `test/noryx_state_test.dart` cover invalid and oversized fields, journal omission of user-controlled values, replay expiry, acceptance at the exact configured maxima, fail-closed registry saturation without evicting a still-live ID, and replay rejection across two separately constructed `GeminiService` instances.

A final source review also corrected Python-style string repetition expressions in the Dart journal and state test fixtures. Dart strings cannot be multiplied as Python strings; these fixtures now use `List<String>.filled(...).join()`. The workspace checker rejects that invalid pattern in Dart test sources.

## Verification boundary

The source-contract checker, Python source-packager unit suite, source archive CRC/hash/manifest checks, XML/JSON/YAML syntax checks, relative Dart import-path checks, shell syntax and test-facade Kotlin syntax check are source-level checks only. The complete 137-test Dart suite is declared but **NOT RUN** because Flutter/Dart are unavailable in the authoring environment. Pub dependency resolution, Dart formatting/analyzer, Android Gradle/APK build, ADB installation and physical realme testing also remain NOT RUN.
