# Checkpoint 024 — M007.2 Gemini consent hardening and test-fixture review

**Date:** 2026-12-20  
**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Source stage:** M007 Action Security + M007.1 audit-journal hardening + M007.2 Gemini consent hardening  
**Status:** Source implementation and local source-only checks complete. Archive acceptance is being finalized. Flutter/Dart and Android/realme execution remain NOT VERIFIED.

## Changes in this checkpoint

1. Bounded consent task IDs to the existing ASCII grammar and 128-character maximum.
2. Bounded exact consented prompt text to 64 KiB UTF-8 and explanatory reason to 240 characters.
3. Replaced the unbounded replay set with an expiry-aware 512-entry ordered registry. It prunes expired records and fails closed at capacity rather than evicting a still-valid consumed ID.
4. Kept replay consumption before the first asynchronous boundary so concurrent calls cannot reuse a grant.
5. Injected the journal and clock for deterministic test construction.
6. Removed user-controlled task IDs, consent reasons and prompt text from Gemini runtime-journal events.
7. Added regression tests for bounds, journal privacy, expiry, exact maximum acceptance, registry saturation/replay retention and cross-instance replay protection.
8. Corrected Python-style string multiplication in Dart test fixtures in both `test/noryx_state_test.dart` and `test/runtime_journal_test.dart`. Added a workspace assertion against this invalid fixture pattern.

## Test inventory

- M006 and earlier: 95 declarations.
- M007 action policy/router: 26 declarations.
- M007.1 journal: 10 declarations.
- M007.2 Gemini consent: 5 declarations.
- **Total: 137 declared Dart tests. All 137 are NOT RUN** because Flutter and Dart are unavailable.

## Source-only checks

- Workspace source-contract checker: see final run recorded in `.agent/STATE.md` and `TEST_RESULTS.md`.
- Source packager standard-library unit suite: 7/7 expected.
- Python AST, Android XML, project JSON, Pubspec YAML syntax, relative Dart import paths, shell syntax and Kotlin test-facade syntax checks were run separately.
- `git diff --check` run before checkpoint.

These checks do not establish Dart parser/type-check success, Pub dependency resolution, Android compilation, APK generation, ADB installation or physical-device runtime behavior.

## Security limits retained

- Gemini remains optional and disabled by default.
- All default `GeminiService` instances share one `GeminiConsentReplayRegistry.shared`, so a one-use task ID cannot be replayed through a second service object created by another screen. Tests can inject isolated registries.
- Each generation call still requires a fresh UI-issued, exact-task consent grant.
- No silent cloud fallback, background cloud request or new HTTP client was added.
- M007 caller policy remains unchanged: only the explicitly allowlisted interactive UI principal is admitted; voice/LLM/background/external principals remain denied.
- Production voice command execution remains disabled.
- The runtime journal is bounded and privacy-minimized but not encrypted or tamper-proof.

## Next exact action

Complete final source archive packaging, verify its detached checksum and internal manifest, extract into a new directory while preserving POSIX executable bits, run the workspace checker and packager tests from the extracted copy, then commit the final source state. The next product acceptance gate remains Windows Flutter/Pub/analyzer/test/Gradle build and physical realme device testing. Do not begin speaker-verification integration until that gate passes.
