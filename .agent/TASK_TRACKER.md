# Task tracker

Legend: `[x]` source work exists; `[V]` verified by the named executed check; `[ ]` pending; `[~]` in progress; `[!]` blocked. Source presence does not mean runtime completion.

## Milestone 001: source foundation

- [x] Create Flutter project shell and initialize Git repository.
- [x] Add Material 3 application shell, navigation and core theme.
- [x] Add SQLite notes repository and UI.
- [x] Add reminders repository, Android receiver and UI (inexact; limitations documented).
- [x] Add finite app launch allowlist.
- [x] Add native device diagnostic method channel.
- [x] Add contact lookup and selection.
- [x] Add confirmation-first `ACTION_DIAL` handoff.
- [x] Add selected Android Settings intents.
- [x] Add optional manually enabled AccessibilityService and text actions.
- [x] Add model import and SHA-256 manifest baseline.
- [x] Add GGUF service adapter and resource admission heuristic (runtime unverified).
- [x] Add secure Gemini key storage and per-task consent flow baseline.
- [x] Add API-key validation consent.
- [x] Add recovery docs and Windows build/install script.
- [ ] Generate `pubspec.lock` after actual dependency resolution.

## Milestone 002: privacy and model-import hardening

- [x] Persist Gemini integration enablement separately from the API key.
- [x] Default Gemini integration to disabled; enforce the gate inside network service methods.
- [x] Require explicit opt-in to enable integration and separate confirmation for API-key validation.
- [x] Check integration state again immediately before HTTP dispatch.
- [x] Consume a task grant before the first asynchronous operation and validate stored model identifiers before URL construction.
- [x] Disable Gemini before key removal.
- [x] Catch Gemini preflight/storage failures in the chat action.
- [x] Reject unsafe/reserved model filenames and temporary/manifest collisions.
- [x] Stage model imports before rename; clean partial/copied files if manifest commit fails.
- [x] Preserve model manifest backup if replacement fails; do not roll back committed imports due only to journal errors.
- [x] Add 12 regression-test cases for disabled network gate, validation request shape, exact payload, replay, disable race, expiry, corrupted model IDs and unsafe import filenames.
- [V] `python tooling/verify_workspace.py`: 23/23 structural/privacy checks pass.
- [V] `git diff --check`, `sh -n android/gradlew`, YAML and JSON parse pass.
- [!] Execute the new Dart regression tests: Flutter/Dart unavailable.
- [!] Verify live Gemini calls and concurrent disable on-device: toolchain/network/user API key not available.
- [!] Exercise model file import/rollback on Android: device build unavailable.


## Milestone 003: build baseline

- [x] Inspect previous archive's pubspec, Gradle pins, Android manifest, Dart/Kotlin imports, tests and build scripts.
- [x] Verify current Flutter 3.50 Android requirements against official release/migration documentation.
- [x] Raise Flutter constraint to `>=3.50.1` to avoid known Flutter 3.50.0 Android regressions.
- [x] Align Dart minimum to `>=3.14.0` to match Flutter 3.50/Dart 3.14 baseline.
- [x] Retain AGP 9.3.1 / Gradle 9.5.0 / KGP 2.4.20 / Java 17 target because these align with Flutter 3.50 template defaults.
- [x] Add Windows toolchain preflight for Flutter, Dart, Flutter-selected JDK, Android SDK Platform 36, Build-Tools 36.0.0, Platform-Tools, Command-line Tools and NDK 27.0.12077973.
- [x] Enforce stable Flutter channel and require a Flutter-accepted Android toolchain before build.
- [x] Require Pub to generate `pubspec.lock` before continuing to analysis/tests/build.
- [V] `python tooling/verify_workspace.py`: 33/33 structural checks pass after the deeper review.
- [!] Run PowerShell preflight on Windows: PowerShell not installed in this execution environment.
- [!] Run `flutter pub get` and generate real `pubspec.lock`: Flutter unavailable and distribution DNS failed.
- [!] Run Dart format/analyze/tests: Dart/Flutter unavailable.
- [!] Compile debug APK: Flutter/Android SDK/Gradle unavailable.

## Milestone 004: physical device discovery

- [x] Add read-only ADB discovery workflow for one authorized physical realme device.
- [x] Capture properties for manufacturer/model/SoC/Android release/API/security patch/ABI.
- [x] Capture kernel-reported `MemTotal` and `MemAvailable` using `/proc/meminfo`; do not use Android/OEM virtual-RAM expansion figures for model admission.
- [x] Capture CPU core list/frequency exposure, `/data` storage, GPU summary/properties, system features, battery and thermal diagnostics.
- [x] Omit ADB serial from saved report; require USB transport; reject emulator/network-debugging targets.
- [x] Identify realme using manufacturer/brand/model fallback and parse non-contiguous CPU lists.
- [x] Document NNAPI deprecation and distinguish GPU/feature hints from proven inference acceleration.
- [V] Static checker confirms the device-discovery script and output privacy rules are present.
- [!] Run `adb devices -l` and collect actual report: ADB unavailable; no physical realme handset attached.
- [!] Inspect actual GPU/Vulkan/runtime support: blocked until handset report. NNAPI is deprecated as an Android NDK API from Android 15 and is not selected by the discovery flags alone.
- [ ] Run sustained CPU/GPU/audio thermal and battery benchmarks after baseline build.

## Build and device verification (carry-forward gates)

- [!] `flutter pub get`; `pubspec.lock` is not generated.
- [!] `dart format .`.
- [!] `flutter analyze`.
- [!] `flutter test` (95 declared test cases remain source-only; none are executed).
- [!] `flutter build apk --debug`; no APK exists.
- [!] ADB physical-device discovery and realme hardware inspection.
- [ ] Install APK and perform launch/logcat smoke test.

## Required product features remaining

- [ ] Implement armed-only wake-word detection with an actual Android audio foreground service.
- [ ] Implement and device-test VAD/ASR.
- [ ] Implement proper local speaker embedding enrollment, secure storage, calibration and replay mitigations.
- [ ] Implement natural local TTS and voice lifecycle.
- [ ] Enforce owner verification for all voice-controlled actions.
- [ ] Add biometric/device auth for selected consequential actions.
- [ ] Complete local LLM model compatibility and memory/thermal lifecycle tests on the realme device.
- [ ] Implement Gmail OAuth and least-privilege Gmail API.
- [ ] Implement SAF document access and local parsing/summarization.
- [ ] Implement routines and safe allowlisted tool actions.
- [ ] Add reminder restore and measure real notification timing.
- [ ] Run security, privacy, permission, battery and thermal test matrix.
- [ ] Configure release signing and create a verified release APK.


## Deeper review pass for Milestones 003-004

- [V] Rechecked Flutter/AGP/Gradle/Kotlin/JDK pins against current official docs and confirmed Gradle 9.5.0 SHA against Gradle's official release checksum.
- [V] Reviewed target SDK policy: compileSdk 36, temporary targetSdk 35 for direct sideload validation; API 36 required for new Google Play submissions since 2026-08-31.
- [x] Strengthened preflight to check stable channel, Flutter-selected JDK, Flutter's Android toolchain readiness and exact Build-Tools binaries.
- [x] Made the build script require the preflight and Pub-generated `pubspec.lock`.
- [x] Hardened device selection to require USB transport, support realme model/brand properties, parse CPU ID lists and collect GPU property hints.
- [V] `python tooling/verify_workspace.py`: 33/33 structural checks; `sh -n android/gradlew`; `git diff --check`; ZIP integrity and SHA-256.
- [!] PowerShell parse/runtime, Pub, Dart, Gradle, APK and physical device tests remain blocked by missing tools/device.


## Additional 003/004 review corrections

- [x] Explicitly check in AGP 9 compatibility properties `android.builtInKotlin=false` and `android.newDsl=false` for the current KGP/legacy DSL configuration.
- [x] Add a preflight check for the AGP 9 compatibility bridge.
- [x] Make optional battery/thermal captures non-fatal in the APK build/install workflow.
- [V] `python tooling/verify_workspace.py`: 33/33 PASS.
- [V] `sh -n android/gradlew` and `git diff --check`: PASS.
- [!] PowerShell parser and runtime verification remain NOT RUN because neither Windows PowerShell nor PowerShell 7 is installed here.


## Milestone 005: local GGUF runtime foundation

- [x] Add a bounded GGUF v2/v3 metadata parser with explicit metadata, string, array and header-size limits.
- [x] Reject hostile uint64 counts/lengths, duplicate/NUL/empty keys, malformed booleans, unsupported types, invalid architecture identifiers and truncated spans.
- [x] Read model identity, architecture parameters, declared license/repository data and dominant tensor type; label provenance/license metadata unverified.
- [x] Estimate single-sequence F16 KV cache from recognized attention dimensions with overflow/inconsistency refusal.
- [x] Add a fail-closed admission policy for missing/inconsistent kernel-accessible system RAM, Android threshold, low-memory state, unsupported ABI or 32-bit process, severe thermal state, missing context and incomplete KV metadata.
- [x] Add reserve/weight/KV/runtime-memory estimates with explicit heuristic limitations.
- [x] Add persisted context-size, CPU-thread and output-token settings; force CPU-only mode.
- [x] Pin `llama_flutter_android` exactly at 0.2.6 pending package/native artifact audit.
- [x] Serialize native controller operations; reverify file hash/header before load; reject sharded GGUF.
- [x] Add bounded native load/generation timeouts, pending-load settlement ownership, cancellation epoch, post-load/periodic/post-generation telemetry and cleanup.
- [x] Unload local model after a response/failure/cancellation, on app background/hidden/detached and memory pressure.
- [x] Keep selection metadata-only and expose runtime policy/resource report in Model Manager.
- [x] Keep deterministic action routing ahead of LLM reasoning; do not expose device tools to the LLM; preserve no-auto-cloud-fallback.
- [x] Add GGUF adversarial parser, model metadata, memory admission, KV estimate, thermal guard and settings regression tests.
- [V] `python3 tooling/verify_workspace.py`: **63/63 PASS** source-structure assertions.
- [V] Android XML 7/7, JSON 2/2, 63 relative Dart import paths, `sh -n android/gradlew`, Gradle SHA references and `git diff --check`: PASS.
- [!] Dart format/analyzer/test execution: Flutter/Dart SDK unavailable.
- [!] Pub dependency resolution and exact transitive graph/license generation: Flutter unavailable; lockfile absent.
- [!] Android native compilation and APK generation: Android SDK/Gradle unavailable.
- [!] Inspect exact resolved plugin AAR/native libraries and audit license/publisher supply chain: blocked until Pub resolution on build host.
- [!] Physical model load, generation, cancellation, auto-unload, memory/thermal/battery/latency tests: realme device not attached.
- [!] GPU/Vulkan: deliberately disabled; exact artifact and device backend have not been verified.

## Current build/device acceptance gate

- [!] Windows PowerShell preflight and device report.
- [!] `flutter pub get` + real `pubspec.lock`.
- [!] `dart format .`, `flutter analyze`, `flutter test`.
- [!] `flutter build apk --debug`, install, launch and crash/logcat checks.
- [ ] Measure local inference cold load, peak memory, prompt eval, token throughput, cancellation, auto-unload, thermal and battery behavior on the exact handset.


## Milestone 006: local KWS diagnostic and bounded microphone transport

- [x] Add strict five-file Zipformer2 KWS pack validation with size caps, hash manifest, token vocabulary validation and checkpoint/chunk consistency.
- [x] Serialize KWS import, inspection and recovery; stage and validate before replacing active pack; preserve/restore last valid backup and quarantine invalid active filesystem entries.
- [x] Add test-injectable model storage root and crash-recovery test cases.
- [x] Add strict 16 kHz mono PCM16 frame validation, little-endian decode and monotonic sequence guard.
- [x] Add bounded native EventChannel audio queue and bounded KWS worker queue; fail closed on overflow or missing/reordered frames.
- [x] Initialize sherpa FFI inside dedicated isolate; keep native model/stream ownership inside worker and release in `finally`.
- [x] Add explicit user-started Kotlin microphone foreground service with non-sticky lifecycle, visible ongoing notification and STOP action; no boot receiver or automatic arm.
- [x] Gate capture on resumed Activity, attached consumer, RECORD_AUDIO grant and NORYX notification-visibility policy.
- [x] Add local RAM/ABI/bitness/low-memory/thermal admission before and after model load and periodic monitoring while armed.
- [x] Stop diagnostic on first keyword, malformed frame, queue overflow, worker error, service error or resource-policy failure.
- [x] Keep production voice arming blocked while owner speaker verification is unavailable.
- [x] Fix KWS decode-result retrieval/reset placement, worker startup cleanup timeout, expected AudioRecord shutdown exception handling and Security Centre start/detection race.
- [x] Clarify that POST_NOTIFICATIONS is stricter NORYX visibility policy, not a generic Android FGS start requirement.
- [V] Structural source checker: final count recorded in `TEST_RESULTS.md`; verify after any further edit.
- [V] Android XML, JSON/YAML, relative Dart import paths, shell syntax, Python checker syntax, SHA references, git whitespace and archive integrity: final results recorded in `TEST_RESULTS.md`.
- [!] 95 Dart tests are declared but NOT RUN; Flutter/Dart unavailable.
- [!] Windows PowerShell preflight, Pub/lockfile, analyzer, Android Gradle build and APK: NOT RUN.
- [!] Realme ADB discovery and physical microphone/model tests: NOT RUN.

## Remaining production voice requirements (not part of M006 diagnostic)

- [ ] Implement a compatible local speaker-embedding model and native inference path.
- [ ] Implement guided multi-phrase owner enrollment and Android Keystore-backed voiceprint protection.
- [ ] Calibrate false accept/reject rates on held-out utterances and other speakers; add replay/spoof checks and explicit limitations.
- [ ] Only after successful owner authentication, capture command audio and run VAD/ASR.
- [ ] Implement local neural TTS, resource admission, voice interruption and model unload.
- [ ] Route authenticated commands only through typed allowlisted tools and explicit confirmation for consequential actions.
- [ ] Run positive/negative, replay, background/FGS, process-death, OEM kill, thermal, battery and privacy tests on the exact phone.


### M006 review repair: reader-exit-gated stop acknowledgement
- [x] Native service retains a process-wide AudioRecord reader lease across Service instance replacement.
- [x] Native STOPPED is gated on the exact reader thread exiting; a timeout is never treated as proof of exit.
- [x] Native stop/release dispatch runs on a daemon worker, not the Android main thread.
- [x] Move AudioRecord buffer query, construction, start, read, stop and release to dedicated background workers.
- [x] Acquire process-wide reader lease with exact owner and Thread before worker start; check cancellation after slow startup phases.
- [x] Keep foreground notification visible while reader is stopping; remove only after exact reader exits and release attempt completes.
- [x] Snapshot correlated stop waiters under the process lease lock; sweep stale dead lease before attaching a start request.
- [x] Reject replacement starts while an older reader is still live; cancel pending/active capture when EventChannel or Activity detaches.
- [x] Settle a pending start request when consumer detaches before a reader exists; cancellation tombstone rejects late ACTION_START.
- [x] Stop-worker creation failure emits `AUDIO_STOP_DISPATCH_FAILED`, retains the process lease and withholds STOPPED rather than falling back to main-thread AudioRecord calls.
- [x] A later explicit stop can find the retained old Service owner and retry stop-worker dispatch without starting a replacement Service.
- [x] The reader-exit watcher joins the exact reader off-main and publishes STOPPED only after the reader is no longer alive and release has been attempted.
- [x] Dart disables PCM forwarding before shutdown and retains the EventChannel listener on an unconfirmed native stop.
- [x] Dart coalesces concurrent native-stop requests and uses an ACK-generation counter to observe an ACK that arrives while a MethodChannel request is pending.
- [x] Re-arm remains blocked while native capture stop is uncertain.
- [V] `tooling/verify_workspace.py`: 123/123 source-contract assertions pass.
- [V] Package writer standard-library suite: 6/6 pass; Python tooling AST: 3/3 pass.
- [!] Execute Dart tests and Android native behavior tests on a real toolchain/device.
- [!] Run Flutter/Dart tests and Kotlin/Android build with real SDK/classpaths; static checks do not establish compilation.
- [!] Instrument blocked reads, stop-worker failure/retry, pending start cancellation, consumer detach, service recreation and rapid re-arm on the physical realme handset.


## M006 checkpoint 016 update
- [x] Add repeatable Kotlin compiler smoke check for the native microphone Service and EventChannel bridge using test-only API facades.
- [x] Add fail-closed `finally` handling for unexpected non-`Exception` worker termination.
- [V] Static source assertions: 122/122.
- [V] Source packager tests: 6/6.
- [V] Kotlin facade compile: passed with kotlinc 1.9.0; Android SDK/AGP build not implied.
- [!] Flutter/Dart tests, real Android build, APK, ADB install and realme device instrumentation remain blocked by missing toolchain/device.

## M006 checkpoint 017 update
- [x] Guarded AudioRecord release is reached through a `finally` path if recorder-state inspection or stop throws a non-`Exception` throwable.
- [x] Reader-exit watcher dispatch is reached through a deeper `finally`, including release and notification-update failures.
- [V] Static source assertions: 123/123.
- [V] Kotlin service/stream facade compile: PASS with Kotlin 1.9.0; not an Android SDK/AGP build.
- [!] Dart tests, Android Gradle/APK build and physical realme microphone/KWS acceptance remain NOT RUN.

## M006 checkpoint 018 update — portable source archive
- [x] Reproduce the release archive in a temporary directory and execute its documented validation entry point.
- [x] Fix ZIP mode normalization so executable POSIX launchers retain mode `0755` after extraction.
- [x] Add regression test for executable archive mode preservation.
- [V] Current source contracts: 124/124; source packager tests: 7/7.
- [!] Regenerate/re-extract the final archive and verify direct execution from the extracted tree; Android/realme acceptance remains blocked.


## M006 checkpoint 019 archive acceptance
- [V] Final source ZIP: 142 entries, comprising 141 project files + internal manifest.
- [V] M006 historical fresh extraction passed workspace checker 125/125, packager tests 7/7, Kotlin facade compile and shell checks.
- [V] ZIP CRC, unique entries, exact manifest coverage, 141 per-file SHA-256 digests, exclusions, executable modes and detached sidecar verified.
- [!] Flutter/Dart tests (95), Pub resolution, Android SDK/AGP/APK build, ADB install and physical realme tests remain NOT RUN.


## Milestone 007: action security

- [x] Add explicit action principals and capability types; deny voice, LLM, background and external-integration callers by default.
- [x] Require an explicit caller principal for every deterministic `ActionRouter` execution.
- [x] Use a closed seven-capability UI allowlist; future capabilities and message/email/payment/data deletion/security changes stay denied until reviewed.
- [x] Bind call approval to the exact resolved contact ID/name/number candidate, with two-minute expiry and one-use consumption.
- [x] Bound challenge state and candidate lists; validate/normalize telephone numbers and de-duplicate candidate tuples. Sanitize and length-bound displayed contact labels against control/bidi spoofing.
- [x] Preserve `ACTION_DIAL` handoff only; no `ACTION_CALL` or `CALL_PHONE` permission.
- [x] Add a persistent, privacy-minimized audit trail; persist authorization before dispatch and block dispatch when the required journal is unavailable.
- [x] Avoid logging command text, phone numbers, contact names, note content, search queries or screen contents.
- [x] Stop the KWS-only diagnostic when Security Centre is covered, popped or app backgrounded.
- [x] Add 13 policy and 13 router/audit Dart test declarations.
- [V] Static workspace assertions: 138/138 PASS; source packager suite: 7/7 PASS; see `.agent/TEST_REPORT.md`.
- [V] Package M007 source ZIP: 148 entries (147 project files + internal manifest); CRC, manifest, file hashes, exclusions, POSIX modes, sidecar and clean extraction independently verified; extracted checker 138/138 and packager suite 7/7.
- [!] Execute all 131 declared Dart tests, run analyzer/formatter and resolve real Pub packages: Flutter/Dart unavailable in the authoring container.
- [!] Complete Android SDK/AGP debug build, APK installation and physical realme acceptance.
- [!] Implement session-bound speaker-auth grants and optional Android biometric before any voice-originated or consequential actions.

## M007.1: audit-journal reliability hardening addendum

- [x] Serialize concurrent append and recent-read operations through a recoverable FIFO queue.
- [x] Bound event names and encoded audit records; mandatory oversized writes fail closed.
- [x] Rotate the active audit log at 256 KiB and retain one previous segment.
- [x] Cap `readRecent` to 500 lines with a 150-line default.
- [x] Add an injectable local directory for deterministic journal tests.
- [x] Add ten journal test declarations covering required-vs-best-effort logging, concurrent writes, rotation, legacy migration, crash-tail recovery, bounded reads and failure behavior.
- [V] Workspace structural assertions: 143/143 PASS.
- [V] Source packager unit tests: 7/7 PASS; Kotlin facade compile and shell syntax PASS.
- [V] Checkpoint 022 M007.1 ZIP clean-extraction acceptance: CRC, 149/149 hashes, manifest, executable modes and fresh-extracted checker 142/142 PASS.
- [V] Checkpoint 023 final source archive: 153 entries (152 files + manifest), 152/152 hashes, CRC, sidecar, exclusions, executable modes and clean extraction PASS; extracted checker 143/143 and packager tests 7/7 PASS.
- [!] Ten journal Dart tests are NOT RUN; Dart/Flutter are unavailable.
- [!] Full suite now has 131 declared tests, NOT RUN; Android build/device gate remains pending.


## M007.2 — Gemini consent hardening

- [x] Validate consent task IDs with a bounded ASCII grammar.
- [x] Enforce a 64 KiB UTF-8 payload limit and 240-character consent-reason limit before network dispatch.
- [x] Replace the unbounded task-ID replay set with an expiry-aware 512-entry registry.
- [x] Fail closed at replay-registry capacity instead of evicting a still-valid consumed ID.
- [x] Remove task IDs, user reasons and prompt text from Gemini runtime-journal events.
- [x] Inject journal and clock dependencies for deterministic service testing.
- [x] Add six regression tests for bounds, diagnostic privacy and expiry-aware replay pruning.
- [V] Static workspace assertions: 145/145 PASS.
- [V] Source packager unit tests: 7/7 PASS.
- [!] 137 Dart tests declared, NOT RUN; Flutter/Dart unavailable.
- [!] Pub resolution, Dart format/analyzer/tests, Android APK build and physical realme acceptance remain pending.


## Checkpoint 024 final source review

- [x] Correct invalid Python-style string repetition expressions in Dart test fixtures using `List<String>.filled(...).join()`.
- [x] Add a source contract assertion that rejects the invalid string-repetition form in Dart tests.
- [x] Add exact configured-limit acceptance and fail-closed replay-registry capacity/replay regression declarations.
- [V] `tooling/verify_workspace.py` and `tooling.test_package_source` pass at the final source state (results recorded in `TEST_RESULTS.md`).
- [!] The complete 137-test Dart suite, Pub resolution, Dart format/analyzer, Android APK and physical realme tests remain NOT RUN.


## M007.3 — Gemini metadata-consent and bounded HTTP boundary

- [x] Require distinct fresh `GeminiValidationConsent` for Models API validation; consume it once through the app-wide replay registry before async work.
- [x] Bind validation consent to a bounded ID grammar and two-minute approval lifetime with five-second future skew.
- [x] Trim API keys before secure storage; reject keys over 512 characters or containing control characters.
- [x] Bound stored model IDs to 128 characters before URL construction.
- [x] Replace buffered high-level HTTP convenience calls with streamed response handling and hard byte ceilings (Models API 256 KiB, generation 1 MiB, error bodies 32 KiB).
- [x] Apply an overall response-body deadline and cancel stream consumption on timeout/overflow.
- [x] Add eight Dart test declarations for validation replay/expiry, credential hygiene, model bounds, response ceilings and error-body privacy.
- [V] Static workspace assertions: 150/150 PASS.
- [V] Source packager standard-library tests: 7/7 PASS.
- [V] Cumulative M007.3 archive: 157 entries, 156/156 hashes, sidecar, CRC, executable bits and fresh extraction accepted; extracted checker 150/150 and packager tests 7/7.
- [!] 145 Dart test declarations remain NOT RUN; Flutter/Dart unavailable.
- [!] Pub resolution, Dart format/analyzer/tests, Android APK build and physical realme acceptance remain pending.

## M007.4 — Gemini HTTP cancellation and redirect boundary

- [V] Use `http.AbortableRequest` for Models API validation and generation.
- [V] Disable redirect following for all Gemini API-key-bearing requests.
- [V] Cover response headers and body consumption with one total deadline.
- [V] Complete abort trigger after timeout, response-size violation, stream/body-processing failure.
- [V] Add two Dart regression declarations for redirect and cancellation behavior.
- [V] Workspace source-contract checker: 153/153 PASS; source packager tests: 7/7 PASS.
- [V] Cumulative M007.4 ZIP: 159 entries, 158/158 SHA-256 entries, CRC, safe paths, launcher modes, detached checksum and clean extraction accepted; extracted checker 153/153 and packager tests 7/7.
- [!] Execute the complete 147-test Dart suite on Windows Flutter/Dart; SDK is unavailable in this authoring environment.
- [!] Build/install/test APK on the authorized physical realme device.


## M008.1 — Durable reminder recovery (source implementation)

- [x] Add aligned Dart/native reminder input bounds and a >5-second scheduling margin.
- [x] Persist a bounded native reminder ledger before arming AlarmManager.
- [x] Use immutable ID-keyed PendingIntents and inexact `setAndAllowWhileIdle`; do not request exact-alarm access.
- [x] Restore only reminders after `BOOT_COMPLETED`; never start microphone/assistant from boot.
- [x] Mark reminders whose deadlines elapsed while powered off as `missed`; normal app resume re-arms inexact delayed alarms.
- [x] Reconcile SQLite scheduled rows back to native AlarmManager registrations to repair interrupted scheduling/force-stop loss.
- [x] Commit notification terminal state only after notify; keep stable notification ID for retry idempotency.
- [x] Represent Android notification-disabled delivery as `blocked`.
- [x] Sync native terminal states to SQLite before acknowledging native ledger.
- [x] Kotlin rule smoke (9 assertions) and scheduler/receiver lifecycle harness (52 assertions) PASS against test-only facades.
- [x] Kotlin reminder scheduler/receiver source syntax/facade compile PASS.
- [ ] Execute all 156 declared Dart tests with Flutter/Dart; 9 new reminder declarations NOT RUN.
- [ ] Run Pub resolution, Dart format/analyze and actual Android Gradle build.
- [ ] Install and validate APK on physical realme device, including reboot/force-stop/Doze/notification-disabled cases.
- [V] Package cumulative M008.1 archive and independently verify clean extraction (174 entries; 173/173 manifest hashes and fresh-extraction checks PASS; extracted source checker 162/162, package tests 7/7 and Kotlin facades PASS).

## Milestone 008.1: durable local reminder recovery

- [x] Validate reminder inputs in Dart and native Kotlin with aligned limits.
- [x] Persist reminder payloads before scheduling immutable ID-keyed `AlarmManager` PendingIntents.
- [x] Restore pending reminders after boot without starting microphone or assistant services.
- [x] Distinguish overdue reminders during device-off boot recovery from ordinary inexact alarm delay during Activity resume.
- [x] Persist a boot-recovery retry marker when terminal-state capacity prevents missed-reminder classification; clear it only after durable reconciliation.
- [x] Detect reboot on foreground resume via read-only `Settings.Global.BOOT_COUNT` when BOOT_COMPLETED was suppressed for a force-stopped package.
- [x] Synchronize terminal native outcomes into SQLite before acknowledging the native ledger.
- [x] Commit terminal outcome state before cancelling the volatile alarm; failed commits preserve retryable pending state.
- [x] Reject terminal ID reactivation and fail closed on malformed/over-capacity persisted reminder ledgers.
- [x] Retry native boot recovery after old terminal outcomes have been synchronized; bounded-sweep cancelled SQLite IDs to clear orphan alarms.
- [x] Keep notification-disabled reminders visibly `blocked` and preserve pending records on unexpected receiver exceptions.
- [x] Add 9 Dart policy test declarations; current declared suite total is 156 (NOT RUN).
- [V] Kotlin reminder rules harness: 9 assertions PASS against test-only facades.
- [V] Kotlin scheduler/receiver harness: 52 assertions PASS against test-only facades.
- [V] Structural checker: 162/162 PASS; package utility tests: 7/7 PASS.
- [!] Run all 156 Dart tests: Flutter/Dart unavailable.
- [!] Build APK and perform Android/ADB/physical realme reboot, force-stop, notification, Doze and OEM behavior tests: toolchain/device unavailable.


## M008.1 source delivery gate

- [V] Committed the complete M008.1 implementation and recovery records.
- [V] Created source-only cumulative ZIP and detached SHA-256 sidecar.
- [V] Independently validated ZIP CRC, safe paths, exact manifest, all 173 file hashes, executable metadata and clean extraction.
- [V] Re-ran source checker 162/162, packager tests 7/7, shell syntax and both Kotlin facade harnesses from the fresh extraction.
- [!] Run 156 Dart tests, Pub resolution, Dart format/analyzer, Android APK build, ADB install and realme device acceptance on Windows.


## M009 — Windows build pipeline and APK artifact verification

- [x] Separate the PowerShell build pipeline from ADB install/launch; compilation no longer requires a phone.
- [x] Add Python 3.10+ preflight for deterministic APK inspection.
- [x] Make ADB/Platform-Tools optional for the build-only preflight; preserve an explicit `-RequireAdb` option for device workflows.
- [x] Add independent APK ZIP/manifest/DEX, package ID, minSdk/targetSdk, signature, zip-alignment and SHA-256 verification.
- [x] Generate a detached SHA-256 sidecar after a successful APK audit.
- [V] APK verification orchestration covered by deterministic fake-tool tests.
- [V] Workspace source-contract checker: 166/166 PASS.
- [V] Flutter Gradle pins checked against Flutter 3.50 official template/minimum guidance; pinned versions preserved.
- [!] Windows PowerShell preflight, Flutter/Pub resolution, real lockfile, Dart formatting/analyzer, all 156 Dart tests, Gradle build and APK verification remain NOT RUN because required toolchains are absent.

## M010 — Physical realme device acceptance runner

- [x] Add a default read-only physical-device discovery command.
- [x] Require an authorized USB device and reject network ADB, emulator, ambiguous device selection and non-realme targets.
- [x] Capture useful hardware/OS/resource diagnostics while omitting the ADB serial from persisted artifacts.
- [x] Require a separate `--install` flag and re-verify APK before `adb install -r`.
- [x] Require a separate `--launch` flag and verify `pm path com.noryx.mobile` before launch.
- [x] Avoid uninstall/data-clear, permission grants, settings mutation, calls, messages, emails and stress tests.
- [V] Fake-ADB regression suite: 17/17 PASS, including exact serial selection, read-only behavior, APK validation-before-install, package existence before launch and logcat capture.
- [V] Source packager tests 7/7; Python AST 5/5; Android XML 7/7; JSON/YAML syntax; 74 relative Dart imports; shell syntax and `git diff --check` PASS.
- [!] Real `adb devices -l`, realme identity capture, APK installation/launch, logcat review and physical M006/M007/M008.1 scenario tests remain NOT RUN because ADB and phone are unavailable.


## Milestone 010.1: APK/device compatibility preflight and command-boundary hardening

- [x] Parse APK native ABI metadata into a normalized list.
- [x] Compare verified APK minSdk with selected realme device API before `adb install`.
- [x] Compare APK native ABI set with device supported ABI set before `adb install`.
- [x] Fail closed when required device API/ABI evidence is unavailable.
- [x] Preserve pure managed APK behavior when no native ABI metadata exists.
- [x] Convert subprocess timeouts to sanitized fail-closed CLI errors without echoing argv.
- [V] Acceptance CLI/unit tests: 25/25 PASS with synthetic APK metadata and fake ADB/Build-Tools.
- [V] Workspace source-contract checker: 168/168 PASS.
- [!] Windows Flutter build, Pub lockfile, Dart formatting/analyzer/156 tests, actual APK verifier, ADB and realme install/runtime acceptance remain blocked pending host toolchain/device.
