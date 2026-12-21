# Checkpoint 011: Milestone 005 source review and hardening

**Date:** 2026-12-19  
**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Milestone:** 005, local GGUF runtime foundation  
**Branch:** `main`  
**Base commit at checkpoint creation:** `a00910b64cb498f69c4a72b779ff46ee72d7126e`  
**Working tree:** Contains the uncommitted Milestone 005 implementation and review updates listed below. This checkpoint is a source-state record, not a build result.

## 1. Completed in this checkpoint

- Re-reviewed bounded GGUF v2/v3 parser, metadata model, local runtime policy, Android memory telemetry bridge, local inference lifecycle, secure runtime preferences, Model Manager, Chat routing, app lifecycle handling and tests.
- Added regression coverage for the official dominant `general.file_type` mapping values 0-18 and an unknown future value. The mapping remains distinct from per-tensor `ggml_type`.
- Added an invalidation-epoch check immediately before `LlamaController.generateChat` dispatch after asynchronous preflight and resource-monitor setup. This reduces the race where an app pause/cancellation can occur after the first check but before generation starts.
- Corrected the Android memory label to `System RAM (kernel accessible)`. `ActivityManager.MemoryInfo.totalMem` is kernel-accessible system memory; NORYX does not use OEM virtual-RAM expansion or advertised-memory figures for model admission.
- Corrected dependency evidence: `llama_flutter_android 0.2.6` changelog claims Vulkan is compiled into the native `.so`, adds `detectGpu()`, and contains disposal/streaming fixes. The uploader is marked unverified. The exact resolved archive, ABI-specific `.so` files and handset behavior are not audited; GPU layers remain zero.
- Added documentation for the GGUF little-endian-only parser boundary, dominant-file-type enum, package claims/uncertainty and model-admission limitations.
- Updated recovery instructions, task tracker, worklog, decisions, research, test reports, delivery report and build-state JSON.

## 2. Source files changed / added

### Runtime and platform

- Modified `android/app/src/main/kotlin/com/noryx/mobile/MainActivity.kt`.
- Modified `lib/app/noryx_app.dart`.
- Modified `lib/core/models/noryx_state.dart`.
- Added `lib/core/models/gguf_metadata.dart`.
- Added `lib/core/models/local_runtime_policy.dart`.
- Modified `lib/core/services/action_router.dart`.
- Added `lib/core/services/gguf_inspector.dart`.
- Modified `lib/core/services/local_llm_service.dart`.
- Added `lib/core/services/local_runtime_preferences.dart`.
- Modified `lib/features/chat/chat_screen.dart`.
- Modified `lib/features/home/home_screen.dart`.
- Modified `lib/features/models/models_screen.dart`.

### Dependency and tests

- Modified `pubspec.yaml`; `llama_flutter_android` is pinned exactly to `0.2.6`.
- Modified `test/noryx_state_test.dart`.
- Added `test/local_runtime_test.dart`.
- 42 tests are declared in `local_runtime_test.dart`; 12 existing declarations are in `noryx_state_test.dart`; total = 54 declared Dart tests. None were run in this environment.

### Verification tooling and documentation

- Modified `tooling/verify_workspace.py`; it now contains 63 static/source assertions.
- Modified root `README.md`, `PROJECT_STATUS.md`, `DEVELOPMENT_LOG.md`, `DELIVERY_REPORT.md`, `TEST_RESULTS.md`, `THIRD_PARTY_NOTICES.md`, `BUILD_STATE.json`.
- Added `documentation/MILESTONE_005_LOCAL_RUNTIME.md`; updated `documentation/DEVICE_DISCOVERY.md` and `documentation/MODELS.md`.
- Updated `.agent/BUILD_STATE.json`, `DECISIONS.md`, `MASTER_PLAN.md`, `RESEARCH.md`, `RESUME.md`, `STATE.md`, `TASK_TRACKER.md`, `TEST_REPORT.md`, `WORKLOG.md`, `recovery/LAST_KNOWN_GOOD.md`.

## 3. Verification actually run

- `python3 tooling/verify_workspace.py`: **63/63 PASS**. Structural/source assertions only; not Dart compilation or runtime tests.
- `python3 -m py_compile tooling/verify_workspace.py`: PASS.
- Android XML parsing: 7/7 files PASS.
- Project JSON parsing: 2/2 state files PASS.
- `pubspec.yaml` syntax parse: PASS.
- Relative Dart import paths: 63 resolve.
- `sh -n android/gradlew`: PASS.
- Gradle 9.5.0 distribution checksum references: consistent with the pinned expected SHA.
- `git diff --check`: PASS.
- No package installation, network download or device operation was run.

## 4. Not verified / blocked

The execution environment has Java 21.0.12, Python 3.13.5 and Git 2.47.3, but no Flutter, Dart, Android SDK, ADB, Gradle executable, PowerShell or PowerShell Core. No physical realme handset is attached. Earlier DNS probes to Flutter/Android/Maven distribution hosts failed.

Therefore all of the following remain **NOT RUN**:

- `flutter pub get`; no Pub-generated `pubspec.lock` exists.
- `dart format`, `flutter analyze`, `flutter test` (54 tests are source only).
- PowerShell script parsing/execution.
- Android Gradle compilation, APK generation, ADB install/launch/logcat.
- Exact `llama_flutter_android` resolved archive/AAR/ABI `.so` inspection.
- GGUF load/generation/stop/dispose, memory peak, token throughput, thermal and battery testing.
- Vulkan feature detection, correctness and benchmark.

No APK, model weights, actual realme report or benchmark is included.

## 5. Current architectural guardrails

- Android memory admission uses `MemoryInfo.totalMem`, `availMem`, `lowMemory` and `threshold`; `totalMem` means kernel-accessible system memory. Do not use vendor virtual RAM/expansion values.
- CPU-only enforced (`gpuLayers=0`). Publisher changelog claims do not replace artifact audit or device testing.
- Model selection is metadata-only; model load is on demand; inference is text-only and exposes no device tools.
- Deterministic Android actions precede model reasoning. No automatic Gemini fallback.
- Every Gemini task requires fresh task-specific consent.
- Voice capture remains disabled until genuine KWS, owner verification and foreground-service controls are implemented and verified.
- Calls remain confirmation-first and use `ACTION_DIAL`.

## 6. Exact next action

On the Windows development host:

1. Run `tooling\verify_build_environment.ps1`.
2. Connect, unlock and authorize the realme handset over USB debugging; run `tooling\collect_device_report.ps1`.
3. Run `tooling\verify_and_build.ps1`; fix the first real Pub/analyzer/test/Gradle failure.
4. Let Pub generate `pubspec.lock`; review and commit it.
5. Audit the exact resolved plugin archive, transitive notices, AAR and ABI `.so` binaries.
6. Install the debug APK; test one legally sourced small GGUF including load, generation, cancellation, unload, app lifecycle and memory pressure. Record cold-load/peak RAM, token rate, latency, thermal state and battery impact.
7. Keep Vulkan disabled until artifact and handset evidence demonstrate correctness and value.

## 7. Recovery note

Read `.agent/RESUME.md` and compare this checkpoint against actual files and Git. Never assume a listed Dart test passed; it has not been executed. The next session must first inspect `git status --short` and `git rev-parse HEAD` before changing files.
