# NORYX Mobile master plan

## Product constraints

- Android application package: `com.noryx.mobile`.
- Flutter/Dart application with Kotlin platform integrations.
- Offline-first; no cloud model fallback.
- Gemini is optional and every task requires a fresh explicit consent dialog.
- Production voice commands remain blocked until real KWS and owner speaker verification are operational and device-tested. A separately labelled KWS-only diagnostic may start capture only after an explicit user tap, permission grants, native foreground-service notification, local model load and RAM/thermal admission; it must stop on wake/error and must never capture a command or execute an action.
- Calls require explicit confirmation and use `ACTION_DIAL`; do not add automatic direct calling.
- Model sizes are selected only after physical handset inspection.
- No fake model state or unsupported capability claims.

## Architecture

- Flutter UI and state coordination under `lib/`.
- Kotlin-only Android integration through a method channel.
- SQLite for local note/reminder metadata.
- `flutter_secure_storage` stores the Gemini API key, selected model ID and separate integration-enabled flag (false by default). Owner biometric/voiceprint encryption and enrollment are not implemented.
- User-selected model packs are copied to app-private storage and indexed with SHA-256 metadata. Import does not assert model compatibility or model license.
- Deterministic action router executes only explicitly mapped native/local actions.
- Gemini is a separate explicitly invoked cloud capability, disabled by default, with a service-enforced enablement gate and short-lived, single-use task grants.

## Milestones

1. **Source foundation (milestone 001):** application shell, notes, reminder scheduling, device diagnostics, allowlisted app launch, contact lookup, confirmation-first dialer, optional accessibility, model import, Gemini consent, recovery and testing scaffolding.
2. **Source hardening (milestone 002):** close the Gemini enablement gate in the service, ensure per-request consent and API-key validation confirmation, harden model-import staging/manifest rollback, add regression tests and structural checks. Source work is implemented; Dart test/build verification is blocked by absent tooling.
3. **Build baseline (source preflight implemented; actual build blocked):** require Flutter 3.50.1+/Dart 3.14+, align AGP/Gradle/KGP/JDK pins, inventory Android SDK/NDK, resolve dependencies, create lockfile, Dart format/analyze/test and compile a debug APK. Do not mark verified before Windows toolchain outputs exist.
4. **Physical device discovery (read-only collector implemented; handset data blocked):** capture exact realme model, SoC, ABI, kernel-reported/available system memory, storage, Android API, GPU/system features, battery and thermal snapshots. Sustained thermals and accelerator suitability require separate benchmarks and must not be inferred from a point-in-time report.
5. **Local model runtime (source foundation implemented; build/device acceptance blocked):** bounded GGUF header inspection, conservative RAM/KV/thermal/ABI admission, exact-pinned llama.cpp adapter, serialized single-controller lifecycle, cancellation/timeout handling, periodic telemetry, CPU-only operation and automatic unload are implemented. Next verify Pub/native artifacts and benchmark model candidates on the physical handset; do not infer runtime support from header metadata or GPU properties.
6. **Voice stack:** (M006) an isolated KWS-only diagnostic now has source for armed-only microphone foreground-service capture, bounded PCM transport, sherpa worker isolate, strict KWS pack import/validation and RAM/thermal checks. It is not a production assistant. Owner speaker embedding enrollment/verification and replay mitigation remain a hard prerequisite before any production voice action; then add post-authentication command capture, VAD, ASR and local neural TTS. Do not enable production voice actions until every security and performance test passes.
7. **Action security:** (M007 source implementation) central principal/capability policy with a closed seven-capability UI allowlist, fail-closed authorization, exact one-use owner-confirmed `ACTION_DIAL`, privacy-minimized local audit events, and KWS lifecycle stop integration. Caller voice sessions remain denied until a real session-bound owner-authentication grant exists. Android biometric integration is not implemented. Dart/Android/device acceptance remains pending. M007.1 source addendum serializes and bounds the audit journal, retains one rotated segment and caps readback; ten journal regression tests are declared but unrun. M007.2 bounds Gemini consent IDs/payloads/reasons, caps live replay state fail-closed, removes raw task IDs/reasons/prompt text from journal events and shares replay state across default service instances; six Dart regression tests are declared but unrun. M007.3 requires explicit one-use consent for Models API key validation, trims/rejects unsafe API keys, bounds model IDs, and streams Gemini response bodies under byte/deadline ceilings; eight additional Dart regressions are declared but unrun. M007.4 uses abortable requests, disables redirects, and applies one total deadline to request and response processing; two regression tests are declared but unrun. The journal is not encrypted or tamper-proof.
8. **Android integrations:** SAF document access, routine engine, selected system controls, notification/reminder recovery and OEM-specific behavior.
9. **Email:** Gmail OAuth with least-privilege scopes, local processing, draft/send distinction, confirmation before sending.
10. **Release hardening:** performance, thermal/battery, accessibility and privacy review; regression suite; signing configuration; release APK.

## Acceptance gates

- No feature is marked verified without a test result.
- No cloud request without a fresh task-specific user grant.
- No email, message or call can be sent/placed silently.
- No voice command execution before owner voice verification is operational.
- A missing or unverifiable model keeps that capability unavailable.
- The application starts and its deterministic functions operate offline.


## Milestone 005 runtime guardrails

- Import is not compatibility. SHA-256 proves local file integrity only.
- GGUF inspection reads metadata only, not tensor descriptors or tensor payloads. The native loader remains the full-format validator.
- A memory-admission PASS is a heuristic, not a guarantee. Use live `ActivityManager.MemoryInfo` values before, after and during inference.
- CPU-only until the exact Android native library is audited and the physical handset is benchmarked.
- Load on demand; unload after generation and on background/memory pressure.
- If the native load future times out, retain exclusive controller ownership until the original native future settles; never race disposal or create another controller.
- Keep LLM reasoning text-only. Deterministic, allowlisted actions remain in the action router.

## Milestone 006 detailed acceptance record

Implemented in source, structurally reviewed, but not build/device verified:

- KWS model pack and model-store import/recovery: five required artifacts, filename/chunk/checkpoint checks, tokenizer vocabulary, bounded size, SHA-256 manifest, stage/validate/rename/rollback, serialized inspect/import/recovery.
- Audio path: user tap -> model validation -> resource admission -> isolate startup -> EventChannel attach -> visible Activity/permission gate -> Kotlin microphone FGS -> PCM16 stream -> bounded worker queue -> local KWS -> stop on first wake/error.
- Worker: FFI initialization occurs in worker isolate; KWS native objects are freed in `finally`; decode result is checked/reset inside `isReady()` loop; first hit terminates processing; bounded native cleanup grace period on startup failure.
- Native AudioRecord lifecycle: minimum-buffer query, construction, start, blocking read and guarded release run on the capture owner; stop attempts run on a separate daemon and may be retried by the owner after the daemon settles. All hardware calls remain off the Service main thread; startup cancellation is checked after slow stages.
- Native stop: process-wide reader lease with exact thread and immutable capture ID; stop dispatch off-main; acknowledgement is gated on reader exit/release attempt; FGS notification remains visible while stopping; failed stop-worker dispatch retains the lease for retry.
- Concurrency repairs: pending waiter IDs snapshot under lock; stale dead lease sweep before new start registration; no second reader while a previous lease remains; EventChannel/Activity detach cancels pending and active sessions; late cancelled starts are rejected.
- Dart retains the EventChannel and refuses re-arm while native shutdown is uncertain.
- Android 13 notification semantics: platform does not require POST_NOTIFICATIONS just to start an FGS, but NORYX intentionally does so the notification drawer exposes the active state and Stop control.

Unfinished and deliberately blocked: speaker embedding, guided enrollment/calibration, anti-replay checks, command capture, VAD, ASR, TTS, production voice execution, Android runtime build, real model/positive-negative trials, physical battery/thermal measurements. Do not mark Milestone 006 verified until Flutter test, actual native graph load and physical-phone microphone tests are recorded.

## Next gate after M007 source delivery

Run the Windows Flutter/Android build preflight and read-only physical-device report. Resolve Pub and generate a real `pubspec.lock`, format/analyze/test, build APK, install/launch/logcat, then execute M006/M007 tests on the actual handset. Review call confirmation, `ACTION_DIAL`, journal fail-closed behavior and the route-driven KWS stop. Only after the baseline app and M006/M007 acceptance should owner speaker enrollment/verification be implemented and calibrated. Voice-originated actions require a session-bound owner-authentication grant; the enum label alone is not authority. Do not enable production commands before real model/runtime/security evidence.


## M008.1 — Reminder recovery source slice

Source implementation is present for durable reminder alarms: native bounded ledger, explicit protected boot receiver, inexact idle-safe scheduling, crash/force-stop re-registration from SQLite, read-only BOOT_COUNT reboot fallback, durable boot-retry marker, fail-closed terminal synchronization, notification delivery ordering and disabled-notification status. This is a narrow M008 source slice, not completion of all Android integrations. The Android SDK build and physical realme validation remain the acceptance gate before claiming M008 runtime completion. See `documentation/MILESTONE_0081_REMINDER_RECOVERY.md`.

## Operational acceptance sequence after M008.1

The next two numbered milestones are explicit operational gates, not feature expansion:

### M009 — Windows build pipeline and APK artifact verification

- Separate source/build validation from device installation.
- Validate the pinned Flutter/Dart/JDK/Android SDK/NDK environment before dependency resolution.
- Require Pub to generate a real `pubspec.lock`; format, analyze and run the full Dart suite before building.
- Build a debug APK without requiring ADB or a connected handset.
- Independently verify APK ZIP integrity, package ID, min/target SDK, signature, zip alignment and SHA-256 using Android Build-Tools.
- Do not call M009 runtime-accepted until the actual Windows script runs with the complete toolchain and the APK passes the artifact verifier.

### M010 — Physical realme device acceptance

- Default device discovery must be read-only.
- Require exactly one authorized USB ADB target, or an explicit serial when multiple devices are attached; reject emulator, network ADB and non-realme devices.
- Capture device model/SoC/ABI, RAM/storage, Android API, CPU, battery, thermal and GPU hint properties; omit ADB serial from persisted report.
- Require explicit `--install` for APK installation and explicit `--launch` for app launch. Re-verify the APK immediately before install; confirm package path before launch.
- Never automatically grant permissions, clear app data, uninstall, call, message, email, alter settings or run stress tests.
- Run the manual M006/M007/M008.1 regression plan on the exact handset. Record OEM-specific behavior and retain production voice restrictions.

### Following work

Only after M009's Windows build gate and M010's physical-device gate pass should the project proceed to owner speaker-verification architecture, local voice enrollment/calibration, post-auth command capture, ASR/TTS and wider Android automation. Source-only checks do not satisfy either acceptance gate.


## M010.1 — pre-install compatibility safety gate

Before the first real handset install, the acceptance runner validates APK `minSdk` against the device API and APK native ABI entries against device-supported ABIs. This is a preflight only; Android Package Manager remains authoritative. Unknown/incompatible evidence blocks the install call. Native tool timeouts become sanitized failures. See `documentation/MILESTONE_0101_PREINSTALL_COMPATIBILITY.md`.
