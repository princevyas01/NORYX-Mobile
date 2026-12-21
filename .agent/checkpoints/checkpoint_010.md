# Checkpoint 010: Milestone 005 local GGUF runtime foundation

**Date:** 2026-12-19  
**Branch:** `main` (verify current Git HEAD when resuming)  
**Stage:** Milestone 005 source implementation added; structural checks pass; Dart/build/device runtime gates blocked.

## Completed source work

- Bounded GGUF v2/v3 header inspector (metadata only), hostile input limits and malformed field rejection.
- GGUF metadata type, identity/context/attention values, dominant tensor type and single-sequence F16 KV estimate.
- Conservative RAM/low-memory threshold/ABI/thermal/context admission policy with refusal semantics.
- Secure runtime preferences and CPU-only mode enforcement.
- Exact pin `llama_flutter_android: 0.2.6`; model rehash and header inspection before load.
- Single native controller serialization, bounded load/generation, timeout cleanup ownership, invalidation/cancel, pre/post/periodic live telemetry, auto-disposal.
- Model selection is metadata-only; deterministic action routing precedes text reasoning; no device-control tools are exposed to the LLM; no cloud fallback.
- Unload on app pause/hidden/detached and Android memory pressure.
- Runtime controls/report, test cases, engineering documentation and recovery handoff updated.

## Files created

- `lib/core/models/gguf_metadata.dart`
- `lib/core/models/local_runtime_policy.dart`
- `lib/core/services/gguf_inspector.dart`
- `lib/core/services/local_runtime_preferences.dart`
- `test/local_runtime_test.dart`
- `documentation/MILESTONE_005_LOCAL_RUNTIME.md`

## Files modified

- `pubspec.yaml`, `THIRD_PARTY_NOTICES.md`, `android/app/src/main/kotlin/com/noryx/mobile/MainActivity.kt`
- `lib/app/noryx_app.dart`, `lib/core/models/noryx_state.dart`, `lib/core/services/action_router.dart`, `lib/core/services/local_llm_service.dart`
- `lib/features/chat/chat_screen.dart`, `lib/features/home/home_screen.dart`, `lib/features/models/models_screen.dart`
- `test/noryx_state_test.dart`, `tooling/verify_workspace.py`
- root README/status/log/test/delivery docs and `.agent` state/plan/tracker/decisions/research/test/recovery documents.

## Verification

- `python3 tooling/verify_workspace.py`: 54/54 PASS.
- Android XML: 7/7 parse; JSON: 2/2 parse; relative Dart imports: 63 resolve.
- `sh -n android/gradlew`, Gradle checksum references, `git diff --check`: PASS.
- Dart tests: 40 new Milestone 005 cases plus 12 prior regression cases written but NOT RUN. PowerShell, Pub, Gradle/APK, ADB, native artifact and physical handset tests NOT RUN.

## Risks and blockers

- No Flutter/Dart/Android SDK/ADB/Gradle/PowerShell in environment; no handset.
- No Pub lockfile; no compiled APK.
- Native plugin and binary compatibility unverified; publisher is marked unverified.
- Memory estimates are policy heuristics, not allocation guarantees.
- GPU/Vulkan deliberately disabled.
- No model weights included.

## Exact next task

On Windows run `tooling\verify_build_environment.ps1`, collect one authorized realme USB report with `tooling\collect_device_report.ps1`, then run `tooling\verify_and_build.ps1`. Fix build failures from real output. Audit resolved `llama_flutter_android 0.2.6` native artifacts, then test a small lawful GGUF on the phone. Record memory/latency/thermal/battery results before model selection or any GPU decision.
