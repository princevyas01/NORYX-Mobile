# Checkpoint 020 — M007 action security source implementation

**Date:** 2026-12-20
**Project:** NORYX Mobile (`com.noryx.mobile`)
**Milestone:** 007 — Action Security
**Stage:** Source implementation and recovery docs added; structural checks/package checks pending at checkpoint creation; Dart/Android build and physical handset acceptance remain NOT RUN.

## Baseline and provenance

- Recovered baseline archive: `NORYX_MOBILE_FLUTTER_MILESTONE_006_REVIEWED.zip`.
- ZIP sidecar SHA-256 was checked before extraction: `41dc95149a406c8a1cccef806091ec66239512f05b9c4aca76b4054e174e3dc0`.
- Fresh repository baseline commit before M007 changes: `20fa4f3ec0cd250de27738d0a6ee72ee2d4336b3`.
- Branch: `main`.
- Git history was not present in the incoming archive; this workspace has a newly initialized repository.

## Roadmap selection

The recovered master plan explicitly lists Milestone 007 as Action Security. M006 KWS diagnostic remains source-only and production voice remains locked. Speaker enrollment/verification is still a separate hard prerequisite before voice commands; this checkpoint does not start or claim that work.

## M007 implementation

- Added `lib/core/services/action_security_service.dart`: explicit caller principal/capability types, closed seven-capability UI allowlist with future-capability default-deny, bounded/validated candidates, immutable two-minute one-use call challenges and secure random challenge IDs.
- Updated `lib/core/services/action_router.dart`: mandatory principal argument, policy checks before each deterministic action, exact call confirmation before `ACTION_DIAL`, privacy-minimized audit events and a fail-closed mandatory pre-dispatch journal write.
- Updated `lib/core/services/runtime_journal.dart`: `recordRequired` rejects uninitialized audit storage. A failed issuance-audit write revokes the just-created pending challenge.
- Updated `lib/features/chat/chat_screen.dart`: exact target and expiry displayed; cancellation/approval flow consumes confirmation state; no direct bridge invocation from the screen; cancellation avoids state updates after widget disposal.
- Updated `lib/core/services/noryx_controller.dart`: voice caller remains blocked while owner verification is unavailable; a voice principal is also denied by the policy.
- Added `lib/core/navigation/noryx_route_observer.dart`, registered it in `NoryxApp`, and updated Security Centre to stop the KWS diagnostic when obscured, popped or backgrounded.
- Added `test/action_security_test.dart` (11 declarations) and `test/action_router_security_test.dart` (13 declarations).
- Added `documentation/MILESTONE_007_ACTION_SECURITY.md`.
- Updated `tooling/verify_workspace.py` with M007 contracts.

## Security limits

- The policy is application-layer only, not an Android sandbox.
- `ActionPrincipal.verifiedVoiceSession` is not a credential and has no authority.
- No BiometricPrompt integration exists.
- No `ACTION_CALL` or `CALL_PHONE` permission exists.
- Message, email, payment, data deletion and security-setting changes remain denied/unimplemented.
- Audit events omit query text, phone number, contact name, note body and screen contents. Authorization must be durably written before dispatch; outcome logging after an irreversible OS handoff is best effort.

## Expected tests and actual status

- M007 declares 24 new Dart tests across two files. NOT RUN because Flutter and Dart are absent.
- M006 already declared 95 Dart tests. Overall source declaration inventory is 119 tests. None are run in this authoring environment.
- Do not use a static source checker result as a substitute for Dart analysis or tests.

## Environment

Available: Python 3.13.5, OpenJDK 21, Kotlin compiler 1.9.0, Git. Missing: Flutter, Dart, Android SDK/`android.jar`, Gradle executable, ADB, PowerShell and physical realme handset.

## Current executed verification

- Workspace source-contract checker: **137/137 PASS**.
- Source packager tests: **7/7 PASS**.
- Python AST: **3/3 PASS**; Android XML: **7/7 PASS**; JSON: **2/2 PASS**; pubspec YAML parse: PASS; relative Dart imports: **74/74 resolved**.
- `sh -n` for Gradle bootstrap and Kotlin syntax helper: PASS.
- Kotlin 1.9.0 facade compile for M006 voice service/stream: PASS; this is not an Android SDK build.
- `git diff --check`: PASS.
- M007 tests: **24 declared (11 policy + 13 router/audit), NOT RUN** because Flutter/Dart are absent.
- Android Gradle/APK/ADB/realme checks: NOT RUN.

## Exact next action

Commit the current M007 source and recovery docs, package the M007 source ZIP, then extract it into a clean directory and repeat workspace, packager, shell, Kotlin facade and archive integrity checks. Then report unrun Dart/Android/device gates honestly.

## M007 follow-up hardening (same milestone, post-checkpoint)

- Contact labels used for call-confirmation display now have bounded raw/normalized lengths, C0/C1 and bidi control stripping, and whitespace collapse to reduce visual spoofing via contact metadata. Added tests for bidi/newline injection and overlong names.
- Chat confirmation stores the selected target in a final local before asynchronous dialog capture.
- M007 test declarations now total 26 (13 policy + 13 router/audit); overall declaration inventory is 121 including prior source tests. All Dart tests remain NOT RUN.
- Latest workspace source-contract checker: **138/138 PASS**. Package and clean-extraction acceptance still pending.

## M007 source archive acceptance

- `NORYX_MOBILE_FLUTTER_MILESTONE_007_ACTION_SECURITY.zip` generated with 148 entries: 147 project files plus the generated `SOURCE_ARCHIVE_MANIFEST.sha256`.
- Independent clean extraction verified ZIP CRC, unique safe paths, exact manifest coverage and all 147 SHA-256 file digests. Exclusion checks found no `.git`, build/cache output, secrets, model weights, binaries or nested archives.
- POSIX modes verified: `android/gradlew` and `tooling/check_kotlin_service_syntax.sh` are `0755`; ordinary source and manifest files are `0644`.
- Detached `.sha256` sidecar verified. Fresh extraction passed `tooling/verify_workspace.py` **138/138** and `tooling.test_package_source` **7/7**; Kotlin test-facade compile and shell syntax checks passed again.
- No Flutter/Dart test, Pub resolution, Android SDK/AGP build, APK, ADB or physical realme acceptance was performed.
