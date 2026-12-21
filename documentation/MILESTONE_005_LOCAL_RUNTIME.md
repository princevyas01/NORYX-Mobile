# Milestone 005: local GGUF runtime foundation

**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Status:** Source implementation and structural verification complete; Dart/native build, model inference and handset acceptance remain NOT RUN.  
**Scope:** Safe model inspection, conservative admission, serialized native lifecycle, CPU-only execution, and user-visible runtime controls.

## 1. Outcome

Milestone 005 turns the previous generic GGUF loading adapter into a controlled, on-demand local inference path. It does not claim that arbitrary GGUFs are supported, that a model fits because a heuristic passes, or that inference works on the target realme handset. No model weights are bundled and no model is selected by default.

A user imports a model into NORYX's app-private model store, inspects its metadata, and explicitly selects it for reasoning. Selection is metadata-only: weights are not loaded. When a text command is not handled by the deterministic action router, Chat asks the user-selected local model to reason. The service re-verifies the SHA-256 manifest entry and GGUF header, performs a conservative initial admission, releases any previously resident controller, samples Android resource telemetry again after that release, reapplies admission and only then creates the native controller. It disposes the model after the response or any failure/cancellation path.

## 2. Source components

| Component | Responsibility |
|---|---|
| `lib/core/models/gguf_metadata.dart` | Typed model identity, architecture/context fields, dominant tensor type label and bounded F16 KV-cache estimate. |
| `lib/core/services/gguf_inspector.dart` | Read-only GGUF v2/v3 header inspection with input/count/string/array limits and malformed-field rejection. |
| `lib/core/models/local_runtime_policy.dart` | Conservative pre-load RAM/ABI/thermal/context admission and live inference interruption policy. |
| `lib/core/services/local_runtime_preferences.dart` | Securely persisted, validated context/thread/token choices and selected-model path. GPU mode is forced to CPU-only. |
| `lib/core/services/local_llm_service.dart` | Single-controller serialization, integrity recheck, bounded load/generation operations, live telemetry checks, cleanup and unload behavior. |
| `android/.../MainActivity.kt` | Android `ActivityManager.MemoryInfo` totals, available bytes, low-memory flag and threshold, plus device/ABI/battery/thermal telemetry. |
| `lib/features/models/models_screen.dart` | Metadata inspection, policy explanation, local resource card, context/thread/token controls and metadata-only model selection. |
| `lib/features/chat/chat_screen.dart` | Deterministic action router first; local reasoning only for unhandled text; explicit no-cloud-fallback behavior. |
| `lib/app/noryx_app.dart` | Unload on app pause/hidden/detached and Android memory-pressure callbacks. |
| `test/local_runtime_test.dart` | GGUF parser adversarial fixtures, memory admission, KV estimation, runtime configuration and live guard tests. |

## 3. GGUF inspection boundary

The inspector reads the GGUF magic, supported version (v2/v3), tensor/metadata counts and metadata key/value section. It does not read tensor payloads and does not validate the complete tensor descriptor/data section. The native llama.cpp loader remains responsible for validating the full model.

Explicit parser limits:

- Header inspection window: 64 MiB.
- Metadata entries: at most 100,000.
- Tensor count: at most 10,000,000 for header parsing; zero tensors are inspectable but rejected for LLM runtime admission.
- Metadata strings: at most 1 MiB each.
- Metadata keys: at most 1 KiB.
- Captured identity strings: at most 4 KiB.
- Metadata arrays: at most 500,000 elements.
- Duplicate keys, empty/NUL keys, malformed booleans, unsupported scalar types, wrong types for captured fields, truncated spans, high-bit uint64 values outside the supported signed range, and non-canonical architecture identifiers are rejected.

The parser extracts `general.architecture`, common identity/license/repository fields, `general.file_type`, and architecture-prefixed block/context/attention dimensions. `general.file_type` describes the dominant tensor type; it is not an audit of each tensor's quantization. Its display labels follow the GGUF specification's `general.file_type` enumeration, which is distinct from the per-tensor `ggml_type` enum. Values are interpreted as little-endian; big-endian GGUF is outside this inspector's supported input set.

Author, repository, declared license, license link and homepage fields originate from the model file itself. They are displayed as **unverified**. SHA-256 proves only that the imported file matches the digest in NORYX's local manifest; it does not prove provenance, license correctness, model quality, or redistribution rights.

## 4. Memory admission model

Before native controller creation, the service requires fresh Android telemetry. It performs an initial safety admission while any previous model may still be resident, unloads that model only after the initial admission passes, then takes a second telemetry snapshot and uses that second snapshot for final admission and CPU-thread selection:

- Android-reported system RAM accessible to the kernel (`ActivityManager.MemoryInfo.totalMem`); this is not a retail RAM label or Android virtual-RAM expansion value.
- Available RAM (`availMem`).
- Android low-memory threshold (`threshold`).
- Android low-memory flag (`lowMemory`).
- Device-supported ABI includes `arm64-v8a`, and `android.os.Process.is64Bit()` confirms NORYX itself is executing in a 64-bit process (the device ABI list alone does not prove the app process bitness).
- Thermal state is not severe/critical/emergency/shutdown.
- GGUF has tensors, an explicit context length and enough recognized attention metadata for a KV estimate.

The conservative planning estimate is:

`estimated_peak = ceil(model_file_bytes * 1.20) + F16_KV_estimate + 384 MiB`

`required_system_reserve = max(1.25 GiB, ceil(20% * physical_RAM), Android_low_memory_threshold)`

The model is admitted only when:

`available_RAM - required_system_reserve >= estimated_peak`

The KV estimate is for a single active sequence with F16 K/V values and uses GGUF layer count, KV-head count and key/value dimensions (or a guarded head-dimension derivation). Unsupported/inconsistent dimensions, overflow, missing context, missing/invalid RAM readings, impossible thresholds, unavailable RAM, low-memory state, severe thermal status, and unsupported ABI or a 32-bit app process fail closed.

These constants are policy heuristics, not empirical upper bounds. The model's on-disk length is not identical to resident memory, mmap/page-cache behavior varies, native scratch allocations vary by architecture and runtime build, and Android `availMem` can change between checks. A policy PASS is not a guarantee that allocation will succeed. The service checks memory again after model load, every eight seconds during generation, and after generation. The live guard preserves the same required reserve as admission (`max(1.25 GiB, 20% Android-reported kernel-accessible system RAM, Android threshold)`), rather than switching to a smaller emergency-only threshold. Failure to retrieve live telemetry during an active generation stops generation rather than assuming conditions are safe.

## 5. Runtime lifecycle and containment

1. Verify app-private model-store location, manifest byte length and SHA-256.
2. Parse bounded GGUF metadata and reject unsupported/sharded file names.
3. Obtain an initial kernel-accessible/available system memory, low-memory threshold/flag, ABI and thermal snapshot; reject immediately if the model cannot fit even while the previous model is resident.
4. Dispose any previously resident model, obtain a second telemetry snapshot, and repeat admission using this post-release snapshot.
5. Load a single native `LlamaController`; threads are limited to at most four, leaving one visible CPU core free (and reduced under moderate thermal state).
6. Keep GPU layers at zero. Vulkan availability is marked unknown, not false; the exact downloaded native artifact has not been audited or benchmarked.
7. Re-read telemetry after load. If the system reserve is not preserved, dispose the model and refuse to publish it as loaded.
8. Generate bounded text with no action/tool interface. The app's deterministic router is separate and runs first.
9. During generation, monitor telemetry every eight seconds and stop on low-memory, inconsistent telemetry, safety-floor or severe thermal conditions. Recheck once more when generation finishes.
10. Stop and dispose the native controller; clear active-model state. The next text task repeats verification and loading from the beginning.
11. Unload on app backgrounding and Android memory-pressure notifications.

All load/generate/unload operations use a serialized queue and an invalidation epoch. A `Future.timeout` does not cancel the underlying native method. If native loading exceeds five minutes, ownership transfers to a settlement cleanup handler; NORYX does not race a `dispose()` against a still-running load and does not start another controller while the future remains pending. If still unsettled after ten additional minutes, the UI is told to force-close and reopen the app. This is a limitation of the current plugin API, not a claim that native cancellation exists.

## 6. GPU/runtime dependency decision

`llama_flutter_android` is pinned exactly at `0.2.6` rather than using a floating caret range. Package metadata documents Android API 26+, NDK r27+, ARM64 and Vulkan support. The uploader is marked unverified on pub.dev. The 0.2.6 changelog explicitly states that `GGML_VULKAN` is compiled into the native `.so` and adds `detectGpu()`; it also describes fixes for a use-after-free on disposal/engine detach during generation and for stream termination/token ordering. This is stronger evidence than the earlier 0.2.3 changelog, which disabled Vulkan, but it is still the publisher's claim rather than an independent audit of the archive/native binary. NORYX therefore leaves `gpuLayers=0` until the exact resolved package, ABI-specific `.so` files/symbols and physical handset backend are inspected and benchmarked.

Therefore, this milestone forces CPU-only execution. Device GPU properties, Vulkan system properties and Android feature flags are hints, not proof that the packaged llama.cpp binary contains and can use a compatible Vulkan backend. The exact AAR/native libraries must be inspected, then GPU inference must be benchmarked and thermally tested on the handset before offload is exposed.

Alternative `llamadart` was considered but not substituted at this stage. It had a very recent 0.32.0 release at research time, supports a broader backend surface, and uses build hooks to retrieve native runtimes. Changing runtime/package and Android native delivery at the same time as a first build would expand supply-chain and reproducibility risk. Revisit after NORYX has a reproducible Windows build and physical-device baseline.

## 7. Local privacy and actions

The local reasoning path performs no HTTP request. The only Dart HTTP client remains the separate optional Gemini service. Chat's default action is local-first. A deterministic action is executed only by the explicit action router; otherwise the selected GGUF may answer text. The LLM prompt explicitly states that it has no device-control tools and must not claim that a device action occurred. There is no automatic Gemini fallback. Gemini remains a distinct user-triggered operation with fresh exact-text consent.

This is application-level separation, not a formal sandbox against a compromised native runtime. The plugin executes in the app process and can consume substantial CPU/memory. App lifecycle unload is best-effort until device testing confirms callback timing and native disposal behavior.

## 8. Tests added

`test/local_runtime_test.dart` includes 42 fixture/test cases for:

- Valid GGUF v3 identity/architecture/context and dominant tensor type extraction.
- Exact `general.file_type` quantization label mapping for enum values 0 through 18, plus unknown future values.
- Self-declared license/author fields and explicit K/V dimensions.
- String-array skipping and zero-tensor metadata-only inspection.
- Invalid magic/version, unreasonable counts, uint64 high-bit values, malformed architecture, duplicate/NUL/oversized keys, truncated/out-of-file data, wrong metadata scalar types and malformed booleans.
- Header boundary enforcement without allocating the declared large span.
- RAM consistency, low-memory threshold and flag, ABI, thermal conditions, context length, KV metadata consistency and arithmetic overflow.
- CPU thread limiting and moderate thermal behavior.
- Rejecting a 32-bit app process even when the handset advertises arm64 support.
- Runtime preference clamping and forcing CPU-only mode.

The current project has 42 new Milestone 005 test cases plus 12 existing regression cases (54 declared in total). The Dart tests are **written but not executed** because Flutter/Dart are unavailable in this environment. The separate Python workspace checker validates source invariants and file wiring only; it is not a Dart compiler or runtime test.

## 9. Acceptance / pending

| Gate | Status |
|---|---|
| Bounded GGUF header parser source | Implemented |
| Parser adversarial regression tests | Written; not run |
| Android-reported kernel-accessible/available system RAM and threshold/actual-process-bitness telemetry source | Implemented; not device-tested |
| Conservative model admission policy | Implemented; heuristic only |
| Single-controller lifecycle and unload handling | Implemented; native behavior unverified |
| CPU-only local GGUF adapter integration | Implemented; compile/load unverified |
| Deterministic actions before model reasoning | Implemented; existing action behavior not revalidated in this milestone |
| No automatic cloud fallback | Implemented; static structure checked |
| Flutter Pub resolution and lockfile | Not run; lockfile absent |
| Dart format/analyzer/tests | Not run |
| Android Gradle/APK build | Not run |
| Realme hardware discovery | Not run |
| First model load and token generation on handset | Not run |
| Peak RAM, sustained thermal, latency and battery benchmarks | Not run |
| GPU/Vulkan backend audit | Not run; offload disabled |

## 10. Sources

- GGUF metadata specification (including `general.file_type` and attention dimensions): https://github.com/ggml-org/ggml/blob/master/docs/gguf.md
- Android `ActivityManager.MemoryInfo`: https://developer.android.com/reference/android/app/ActivityManager.MemoryInfo
- `llama_flutter_android` package: https://pub.dev/packages/llama_flutter_android
- Package versions/changelog (0.2.6 Vulkan and native lifecycle claims): https://pub.dev/packages/llama_flutter_android/changelog
- Candidate alternative: https://pub.dev/packages/llamadart
- Flutter Android build baseline: https://docs.flutter.dev/release/breaking-changes/android-build-tool-minimum-versions

Verify all external package and API details again at actual Windows build time; source documentation is not a substitute for resolving the package graph and inspecting the downloaded native artifacts.
