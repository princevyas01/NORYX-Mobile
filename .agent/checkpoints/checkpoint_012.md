# Checkpoint 012 — Milestone 006 extended source review

**Date:** 2026-12-20  
**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Stage:** M006 source implemented; structural verification passed; Android/Dart/device acceptance blocked.  
**Branch:** `main` in the new local source snapshot (commit to be recorded after the checkpoint is packaged).

## Verified source state

- M001-M005 application foundation remains present.
- M006 KWS-only diagnostic is wired through Security Centre -> VoiceService -> SherpaSpeechEngine -> SherpaKwsWorker -> Kotlin AudioRecord service/EventChannel.
- KWS model pack validation/import/recovery and RAM/ABI/thermal guard are present.
- Production voice arming remains fail-closed; no command capture after keyword; no speaker verification, ASR, TTS, LLM, Gemini or action is run by M006.

## Changes in this review

- `sherpa_kws_worker.dart`: read/reset keyword result after each decoder call inside the `isReady()` loop; stop consuming queued frames after first wake. If startup fails before command-port publication, wait at most three seconds for isolate exit/native cleanup before forced termination.
- `VoiceCaptureService.kt`: suppress AudioRecord read exceptions caused by intentional stop/release after `running=false`; preserve error reporting for active capture failures.
- `security_screen.dart`: preserve a detected wake phrase when detection arrives in the narrow interval before the asynchronous arm operation settles. Clarify that POST_NOTIFICATIONS is a deliberate NORYX notification visibility policy.
- `MainActivity.kt`: error copy identifies the notification permission check as NORYX's drawer-visible notification/Stop policy.
- `tooling/verify_workspace.py`: add source checks for worker result/read/reset ordering, bounded startup cleanup, AudioRecord intentional-stop handling, notification-policy semantics and startup detection race.
- Updated M006 technical documentation, root test/delivery reports and `.agent` state/recovery documents.

## Actual verification

- `python3 tooling/verify_workspace.py`: 83/83 PASS.
- Android XML: 7/7 parse.
- JSON: 2/2 parse before final build-state refresh; re-run after JSON update.
- Relative Dart imports: 71 resolve.
- Declared Dart tests: 92 (42 local runtime + 12 existing regression + 38 M006); NOT RUN.
- `python3 -m py_compile tooling/verify_workspace.py`: to be rerun after final doc update.
- `sh -n android/gradlew`: to be rerun.
- `git diff --check`: to be rerun after Git initialization/commit.
- Flutter/Dart/Android SDK/Gradle/ADB/PowerShell absent. No realme device attached.
- No Pub lockfile, APK, model weights, native model load or real handset report.

## Known defects/limits still open

- No Dart type-check or test execution.
- No Android/Kotlin build; native service not compiled here.
- No exact resolved sherpa AAR/ABI `.so` or dependency-license audit.
- No actual ONNX graph load, keyword accuracy, false accept/reject, latency or sustained resource benchmark.
- Speaker embedding, owner enrollment, replay protection, VAD, post-auth command capture, ASR, neural TTS and production voice actions remain unimplemented.
- Model pack hashes prove local byte integrity, not original source/provenance or redistribution rights.

## Exact next action

Run final static/doc/manifest/archive checks, initialize and commit the source snapshot, package `NORYX_MOBILE_FLUTTER_MILESTONE_006_SOURCE.zip` and its SHA-256 sidecar. The next external acceptance gate is Windows toolchain + physical realme build/install/test, not enabling production voice commands.
