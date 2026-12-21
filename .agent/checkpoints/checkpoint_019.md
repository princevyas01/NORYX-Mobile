# Checkpoint 019 — M006 final source archive and recovery handoff

**Date:** 2026-12-20
**Project:** NORYX Mobile (`com.noryx.mobile`)
**Milestone:** 006, user-tapped local KWS diagnostic and bounded PCM microphone transport
**Stage:** source/recovery checkpoint committed; final portable source archive generated and verified from a fresh extraction. Android build and physical handset acceptance remain NOT RUN.

## Recovery provenance

The prior reviewed ZIP intentionally omitted `.git`. The source tree was extracted into a fresh workspace and a new local Git repository was initialized so this continuation has durable version history. The recovered baseline commit is `a70294c100d2c2e1f3c9ed43f6bbf16da8b14e6e`; checkpoint 019 source/recovery/documentation is committed at `357466398e9c49b9df55f2efcc366a4d602565a7`; final provenance metadata is committed at `118cee044cc4005a5d7300f3bf7a4ea557d5b110`. Earlier Git object IDs mentioned in older work logs refer to a repository that was not included in the release ZIP and cannot be inspected in this recovered workspace. They are historical provenance notes, not commits in this fresh repository.

## Current source state

- M001-M002 Flutter app foundation, local SQLite notes/reminders, selected Android bridges, secure Gemini key storage and explicit per-task cloud consent are retained.
- M003-M004 Windows toolchain preflight and read-only realme ADB discovery scripts are retained. They have not been run on the user's Windows machine.
- M005 bounded GGUF metadata inspection, conservative memory admission and serialized CPU-only runtime source are retained. Model runtime is not Android-build or device verified.
- M006 contains user-started local Zipformer2 KWS diagnostic, five-file pack validation/recovery, sherpa worker isolate, bounded mono 16-kHz PCM16 transport and visible Android microphone foreground service. A wake hit stops this diagnostic; no follow-up command is recorded.
- Native `AudioRecord` query/build/start/read/release stay off the Service main thread. Capture is owned by `NORYX-AudioCapture`; off-main stop attempts use `NORYX-AudioStop`. The process-wide reader lease carries exact Service/capture ID/Thread identity. Correlated STOPPED is withheld until the reader thread exits and the guarded release attempt has run. The foreground notification remains visible while shutdown is uncertain.
- Cancellation tombstones reject late START intents. Activity/EventChannel detach, stop-worker retry, stale-lease sweep, pending waiter snapshot and nested cleanup finalizers have source-contract checks.
- `VoiceAuthService.isOperational` remains false. Production voice commands remain disabled. No unauthenticated caller command is accepted.

## Verification run in this continuation

- Static workspace checker: **125/125 PASS** (source contracts and repository structural checks, not language compilers).
- Source packager unit tests: **7/7 PASS**.
- Kotlin 1.9.0 smoke compile: **PASS** for `VoiceCaptureService.kt` and `VoiceAudioStream.kt` against explicit test-only Android/Flutter API facades. This is not an Android SDK/AndroidX/Flutter embedding/AGP build.
- Python tooling AST: **3/3 PASS**.
- Android XML: **7/7 PASS**.
- State JSON files: **2/2 PASS**, byte-equivalent data.
- `pubspec.yaml` YAML parse: PASS.
- Relative Dart import targets: **71/71 resolve**; this is not Dart type checking.
- `sh -n android/gradlew`, `sh -n tooling/check_kotlin_service_syntax.sh`, and Git whitespace validation: PASS.
- Final source ZIP: **142 entries**, comprising **141 project files + internal SHA-256 manifest**.
- Fresh archive extraction: workspace checker **125/125 PASS**; packager tests **7/7 PASS**; Kotlin facade compile and shell checks PASS.
- ZIP CRC, unique inventory, exact internal manifest coverage, all 141 per-file hashes, exclusions, executable/ordinary-file modes and detached sidecar: PASS.
- 95 Dart tests declared and **NOT RUN** because Flutter/Dart are absent.

## Environment and unverified work

Available in the authoring container: Python 3.13.5, OpenJDK 21.0.12, Kotlin compiler 1.9.0 and Git. Missing: Flutter, Dart, Android SDK/`android.jar`, Gradle executable, ADB, PowerShell and an authorized physical realme phone. The environment cannot resolve the Android/Gradle/Pub repositories needed to bootstrap the missing toolchain.

Not verified: Pub resolution or `pubspec.lock`; Dart format/analyzer/tests; real Android SDK/AGP/Kotlin build; AAPT resource linking; APK generation; install/launch/logcat; resolved sherpa AAR/ABI audit; actual ONNX graph load; microphone start/stop behavior on OEM drivers; positive/negative wake trials; RAM/thermal/battery/latency/false-accept/false-reject measurements. No APK, model weights, Pub lockfile or device report is included.

## Git and archive provenance

The release ZIP omits `.git` by design. The final ZIP and detached `.sha256` sidecar were generated from the committed source/recovery state. Run `git rev-parse HEAD` in the extracted workspace to inspect the exact current tip; the release archive intentionally omits `.git`. The archive has been tested after fresh extraction; it is not an APK.

## Exact next action

On Windows 11, run `tooling\verify_build_environment.ps1`; connect and authorize the realme device over USB and run `tooling\collect_device_report.ps1`; then run `tooling\verify_and_build.ps1`. Fix the first real dependency/analyzer/test/Gradle failure and commit the genuine Pub-generated lockfile. After APK installation, execute the M006 stop/start and KWS device acceptance plan. Do not enable production voice commands until local owner speaker verification, replay mitigation, post-wake command capture, VAD/ASR, TTS and typed action authorization are complete and tested.
