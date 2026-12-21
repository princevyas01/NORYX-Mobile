# NORYX Mobile — authoritative project state

**Project:** NORYX Mobile (`com.noryx.mobile`)
**Stack:** Flutter/Dart + native Kotlin Android
**Latest source milestone:** M010.1 — APK/device compatibility preflight and command-boundary hardening.
**Current stage:** M009/M010/M010.1 source workflows and deterministic tests are implemented. Actual Windows Flutter/Pub/Gradle build, real APK inspection, ADB and physical realme acceptance remain NOT VERIFIED.
**Source baseline:** cumulative M009/M010 ZIP; imported source did not include `.git`. A new local Git history is initialized for this continuation and its baseline/import commit is recorded in this checkpoint.
**Latest checkpoint:** `.agent/checkpoints/checkpoint_031.md`
**Current source package target:** `NORYX_MOBILE_FLUTTER_MILESTONE_0101_ACCEPTANCE_HARDENING.zip`

## Objective and safety boundaries

Build an offline-first Android operating agent. Deterministic actions use a reviewed native allowlist. Telephone calls remain `ACTION_DIAL` with exact-target confirmation. Gemini remains disabled by default and requires fresh per-task consent. Production voice commands remain disabled: M006 is a user-tapped KWS diagnostic only; owner speaker verification, replay resistance, post-auth command capture, ASR/TTS and session-bound voice authorization are unavailable.

## Completed source milestones

- M001–M004: Flutter scaffold, local storage/notes/reminders, Android bridges, optional Gemini consent baseline, build/device preflight.
- M005: bounded GGUF metadata inspection, conservative resource admission, serialized on-demand CPU runtime source.
- M006: user-tapped KWS diagnostic, model-pack integrity/recovery, bounded PCM transport, worker isolate, visible microphone foreground service and fail-closed stop lifecycle.
- M007–M007.4: closed action-capability allowlist, exact-target one-use call challenges, bounded privacy-minimized audit journal, Gemini consent/replay protection, bounded/abortable HTTP and redirect restrictions.
- M008.1: durable reminder ledger, boot restore, SQLite reconciliation and explicit terminal states.
- M009: build-only Windows pipeline, Pub lockfile gate, formatting/analyzer/tests, debug APK and APK identity/signature/alignment/hash verifier source.
- M010: read-only realme USB discovery plus explicit install/launch runner.
- M010.1: pre-install minSdk/API and native ABI compatibility checks; sanitized timeout failures.

## Verification performed in this continuation

- [V] M010.1 acceptance-tool tests: 25/25 PASS using synthetic APK metadata and fake ADB/Build-Tools.
- [V] Source workspace assertions: 168/168 PASS.
- [V] Source packager tests: 7/7 PASS.
- [V] Python AST/source compilation, Android XML, JSON/YAML syntax, 74 relative Dart imports and shell syntax: see checkpoint 031 / `.agent/TEST_REPORT.md`.
- [ ] PowerShell parser/runtime validation.
- [ ] Flutter Pub dependency resolution and genuine `pubspec.lock`.
- [ ] Dart format/analyzer and all 156 declared Dart tests.
- [ ] Android Gradle build and real APK signature/alignment verification.
- [ ] ADB discovery/install/launch and physical realme testing.

## Environment blockers

Python 3.13, Git, OpenJDK 21 and Kotlin 1.9 are available. Flutter, Dart, Android SDK/android.jar, Gradle executable, ADB, PowerShell and a physical realme handset are unavailable in this authoring environment. No APK or Pub lockfile exists.

## Exact next action

On the Windows host, run `tooling\verify_build_environment.ps1`, resolve the documented Flutter/Android SDK prerequisites, then run `tooling\verify_and_build.ps1`. Inspect the genuine Pub lockfile, formatter/analyzer output, all 156 Dart test results, debug APK and APK verifier report. Connect the realme phone over USB, run read-only M010 discovery and review the device report. Only then use explicit `--install` and `--launch`; the runner will first check device API/minSdk and ABI compatibility. Execute the M006/M007/M008.1 device regressions. Do not begin speaker-verification implementation or enable production voice commands until this acceptance gate passes.
