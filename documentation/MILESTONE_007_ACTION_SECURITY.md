# Milestone 007 — Action Security

**Date:** 2026-12-20
**Project:** NORYX Mobile (`com.noryx.mobile`)
**Status:** Source implementation added; structural and package verification pending; Flutter/Dart execution and Android/device acceptance not run.

## 1. Scope and security posture

M007 adds a central, fail-closed authorization boundary around deterministic actions. It does not enable production voice commands, add direct calling, or add message/email/payment operations. The only currently accepted action principal is an interactive UI request. Voice, language-model, background-automation and external-integration principals are denied even when a capability is otherwise supported.

This is an application-layer policy boundary. It is not an Android sandbox and does not defend against arbitrary malicious code already executing inside the app process. The `verifiedVoiceSession` enum value is a label, not proof of identity; it intentionally grants no permission. A future authenticated voice path must provide a validated, expiring, session-bound authorization grant rather than trusting this enum value.

## 2. Implemented source changes

### Central policy

- Added `ActionPrincipal` and `ActionCapability` in `lib/core/services/action_security_service.dart`.
- `ActionRouter.execute` requires an explicit principal. There is no implicit/default principal.
- Every deterministic device/local action branch checks its capability before performing the operation.
- Unimplemented consequential capabilities (message, email, payment, user-data deletion and security-setting changes) are denied even for interactive UI.
- The language model continues to receive no device-control tools.

### Confirmation-first calls

- Contact candidates are validated and normalized before they can enter the confirmation flow. Display labels are bounded, whitespace-normalized and stripped of control and Unicode bidirectional override/isolate characters before confirmation.
- Candidate counts are capped at 20; simultaneously outstanding call requests are capped at 16.
- Duplicate contact-ID/number pairs are removed.
- A challenge uses a 128-bit ID generated with `Random.secure()`, expires after two minutes, and snapshots the exact allowed candidate set.
- A challenge is consumed before final validation. Cancellation, expiry, mismatch, altered request details and replay prevent dialer dispatch.
- Only the exact resolved ID/name/normalized-number tuple can be accepted.
- Successful approval hands the normalized number to the existing Android `ACTION_DIAL` bridge. NORYX does not use `ACTION_CALL` and does not request `CALL_PHONE`.

### Native Android defence in depth

- Native contact resolution enforces the same 160-character query maximum and 20-candidate cap as the Dart policy.
- Native dialer handoff accepts only the normalized 6–15 digit telephone form and launches `Intent.ACTION_DIAL`; `ACTION_CALL` is not used.
- The eight app packages in the Flutter action router, Kotlin bridge and Android package-visibility query declarations are verified to match exactly.

### Privacy-minimized audit events

- `RuntimeJournal.recordRequired` fails when the persistent app-private journal is not initialized.
- The router records authorization or denial before a native/local action is dispatched. If that mandatory audit write fails, the action is blocked.
- Dispatch outcomes are recorded without changing the result of an operation that has already completed; a post-dispatch journal failure cannot truthfully roll back a phone dialer or another OS action.
- Events contain only principal, capability, outcome and (on failure) exception type. They do not include raw command text, contact names, phone numbers, note bodies, search queries or screen contents.
- This is privacy-minimized local event logging, not a tamper-proof or externally certified audit log.

### KWS diagnostic lifecycle

- The Security Centre subscribes to route visibility and app lifecycle events.
- The user-tapped KWS-only diagnostic is asked to stop when another page covers Security Centre, Security Centre is popped, or the app leaves the foreground.
- This is a lifecycle safety measure; actual AudioRecord/OEM behavior still requires physical-device testing.

## 3. Added tests

`test/action_security_test.dart` declares 13 cases covering principal gating, high-consequence denial, challenge normalization, one-use consumption, principal rejection at confirmation, exact candidate matching, two-minute expiry, explicit cancellation, malformed candidates, bidi/control-character label sanitization, overlong label rejection, deduplication, pending-request bounds and immutable candidate snapshots.

`test/action_router_security_test.dart` declares 13 cases covering no pre-confirmation dialer, exact once-only dialer handoff, cancellation, language-model and voice-principal denial, punctuation normalization, privacy-minimized audit details, denied-action logging, cancellation logging, fail-closed audit-sink behavior, sanitized handoff-failure events, confirmation revocation when issuance audit fails and oversized call-query rejection.

These are declared source tests only. Flutter/Dart is absent in this authoring environment; they have not been executed or type-checked.

## 4. Explicitly not implemented

- Owner speaker embedding/enrollment/verification and replay resistance.
- Session-bound voice authorization grants.
- Android BiometricPrompt integration.
- Direct calling (`ACTION_CALL`) or `CALL_PHONE` permission.
- Sending SMS/messages, emails, payments or deleting user data.
- Tamper-resistant audit storage.
- Full Android build, APK build, ADB deployment or physical phone verification.

The production voice controller remains locked because `VoiceAuthService.isOperational` remains false. Even a future value of true would not bypass the central action policy: `verifiedVoiceSession` is denied pending an explicit session-grant design.

## 5. Verification boundary

Run `python3 -B tooling/verify_workspace.py`, `python3 -B -m unittest tooling.test_package_source -v`, Python syntax/JSON/XML/YAML/import checks, shell checks, Kotlin facade compile and `git diff --check` in the authoring container. Flutter formatting, analysis, Dart tests, Pub resolution, Android Gradle compilation, APK install and realme device tests remain not run unless a real matching toolchain/device is available.

## 6. Next acceptance gate

The immediate gate is still Windows Flutter/Android toolchain validation and physical realme discovery/build. Once that environment is available, run the existing preflight and device-report scripts, resolve Pub/analyzer/test/build failures, and execute the declared M001–M007 test suite. Keep production voice actions disabled. Speaker-verification implementation and testing remains a separate prerequisite before enabling any voice-originated action.

## 7. Audit-journal reliability hardening addendum

A source review identified two operational weaknesses in the original journal implementation: concurrent callers were not explicitly serialized, and the JSONL file/readback path had no size bound. M007.1 hardens this same security boundary without enabling any new action capability.

- All append and `readRecent` operations now pass through one asynchronous FIFO chain. A failed operation is reported to its caller but does not permanently poison later queue operations.
- Each event is UTF-8 size-bounded to 8 KiB and event names are limited to 80 characters. An invalid or oversized mandatory event throws, so the action router's pre-dispatch audit requirement fails closed.
- The active journal rotates at 256 KiB to one prior segment. The older prior segment is deleted only as part of the next rotation. Each new active segment is bounded by the configured active-file cap plus a record no larger than the record cap; production values keep each segment within the same 256 KiB cap because the record cap is smaller.
- `readRecent` is serialized with appends and capped at 500 lines. Its default remains 150 lines.
- Added `RuntimeJournal.forTesting` to inject a temporary support directory and small size limits without mocking Android plugins.
- Added eight Dart tests for pre-initialization fail-closed behavior, concurrent JSONL appends, oversized-record rejection and queue recovery, rotation, bounded recent reads, and validation failure recovery.

This is still an app-private, non-encrypted, non-tamper-proof log. Rotation creates bounded retention, not a forensic audit guarantee. The tests are declared source tests only and remain NOT RUN until Flutter/Dart are available.
