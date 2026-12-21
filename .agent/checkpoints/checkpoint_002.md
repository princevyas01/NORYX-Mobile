# Checkpoint 002: Milestone 001 source foundation

- Date: 2026-12-19.
- Branch: `main`.
- First source commit: `b9d1653b2c9f0b5c7b3ee6782bab9fa504a0c24e`. Follow-up hardening and recovery-document updates are saved in subsequent Git history.
- Stage: source foundation and static verification; not a complete or build-verified application.

## Workspace provenance

The two source ZIPs described in the supplied handoff were not present as mounted files and did not appear in the Library search/listing. This workspace is a new Flutter + Kotlin source foundation generated from the current detailed requirements. Do not claim it patches or preserves the inaccessible ZIP contents.

## Implemented files and modules

- `lib/`: Flutter application, screens, controllers, local SQLite storage, model import, secure Gemini settings and deterministic command router.
- `android/app/src/main/`: Kotlin method channel, AccessibilityService, reminder receiver, manifest and resources.
- `documentation/`: device test plan, model import guide and security boundary guide.
- `tooling/verify_workspace.py`: dependency-free static workspace checker.
- `tooling/verify_and_build.ps1`: Windows Flutter dependency/format/analyze/test/debug APK/ADB helper.
- Root and `.agent/` recovery documents.

## Features implemented in source

- Dark Material 3 NORYX shell.
- Local notes CRUD/search with SQLite.
- Inexact Android reminders with notification receiver; no reboot restoration.
- Device diagnostics for model, manufacturer, API, SoC, ABIs, CPU, RAM, storage, battery and thermal status.
- App launch limited to a fixed allowlist.
- Contact search gated on `READ_CONTACTS`; multiple matches require selection.
- Call confirmation then `ACTION_DIAL`; no direct call permission.
- Optional user-enabled AccessibilityService, visible text read, password nodes skipped, back/home/recents and exact text click.
- User import of model files and SHA-256 manifest.
- GGUF loading adapter with model integrity and conservative available-RAM gates; hardware behavior unverified.
- Gemini secure key storage, consent before Models API key validation, and fresh short-lived single-use consent before generation.

## Not present / not operational

- No wake-word engine, microphone capture, VAD, ASR, speaker verification, owner enrollment or neural TTS. Voice arm fails closed and RECORD_AUDIO is not requested.
- No Gmail OAuth/Gmail API.
- No routines or SAF document feature.
- No model weights.
- No release keystore.
- No APK.

## Environment and verification

- Java 21.0.12 / Git 2.47.3 observed.
- Flutter, Dart, Android SDK, Gradle and ADB absent.
- No physical realme handset attached.
- Network DNS to the Flutter storage host failed.
- Dart/Kotlin compilation and all Flutter build/test commands remain unrun.
- Final static workspace checker passed 12/12; shell syntax and YAML/JSON checks passed. The Windows PowerShell build/install helper was reviewed and hardened but cannot be executed in this Linux container because PowerShell is missing. Exact outcomes are recorded in `.agent/TEST_REPORT.md` and `TEST_RESULTS.md`.

## Exact next action

Install Flutter stable, Android SDK Platform 36, Android Platform Tools, NDK r27 and Java 17 on the Windows development machine. Connect and authorize the realme phone. Run `python tooling/verify_workspace.py`, then `tooling\verify_and_build.ps1`. Resolve the first actual build errors. Inspect physical device hardware before selecting models.
