# M013: Local model resource policy and measurement plan

**Status:** Research plus a pure Kotlin/JVM admission-policy reference is implemented; native integration and Realme calibration are not started.  
**Gate:** M010.2 must pass and device facts must be collected before model selection or runtime integration.  
**Model decision:** None selected.

## 1. Resource manager design boundary

`reference/m013/ModelAdmissionPolicy.kt` is a deterministic policy function. It does not load models, choose model weights, download artifacts, or perform native inference. Its purpose is to prevent duplicate runtime copies and unsafe load admission once a real Android adapter exists.

The final app must have one model registry and one serialized model lifecycle coordinator. A Flutter screen, voice service, background worker and chat handler must not each instantiate their own copy of a runtime. Every request must go through the same coordinator and artifact digest identity.

## 2. Admission rules implemented in the reference core

A new model load is admitted only if:

1. The descriptor is structurally valid and the device reports API 26+ and a known ABI.
2. The artifact was imported locally through a user-selected flow; it was not silently downloaded.
3. Its SHA-256 has been verified against the selected immutable manifest entry.
4. The exact model/runtime licenses have been reviewed and allow the intended use/distribution.
5. The device ABI is in the model/runtime supported ABI set.
6. No identical resident/in-flight artifact needs to be reused/joined instead.
7. A conflicting digest is not already registered under the same model ID.
8. No low-memory callback is active and thermal severity permits the requested workload priority.
9. `availableRam - estimatedPeakAdditionalAllocation >= OS reserve + minimum post-load headroom`.
10. Resident and concurrent load counts remain within configured limits.

If a different model is already resident, the policy returns an explicit eviction request only when no active inference lease remains. The caller must request unload, wait for native teardown confirmation, refresh telemetry, and retry. The policy never kills an active runtime to force a load.

A loaded exact artifact returns `REUSE_RESIDENT_INSTANCE`; identical in-progress loads return `JOIN_EXISTING_LOAD`. Both require the coordinator to serialize inference unless a runtime has been separately benchmarked and explicitly approved for concurrency.

## 3. Android telemetry adapter

Use Android APIs as follows:

| Value | Native source | Interpretation |
|---|---|---|
| Device API | `Build.VERSION.SDK_INT` | Device compatibility, not the app target SDK |
| ABI | `Build.SUPPORTED_ABIS` | Ordered device-supported ABI list; prefer the first supported ABI declared by the model runtime |
| Total RAM | `ActivityManager.MemoryInfo.totalMem` | Kernel-visible system RAM, not necessarily retail advertised RAM |
| Available RAM | `ActivityManager.MemoryInfo.availMem` | OS estimate of available memory; not absolute app allocation guarantee |
| Low-memory signal | `ActivityManager.MemoryInfo.lowMemory` and component `onTrimMemory` callbacks | Immediate deny for new allocations; existing work should degrade/finish/unload safely according to priority |
| Process PSS | `Debug.getPss()` | Process diagnostics and before/after load benchmark; do not subtract this again from `availMem` |
| Thermal severity | `PowerManager.getCurrentThermalStatus()` and `addThermalStatusListener()` on API 29+ | Use the OS-provided status; map unavailable/error to `UNKNOWN`, never invent a temperature |
| Native runtime state | Single coordinator registry | Exact model ID/digest, loaded bytes estimate, in-flight state and active inference lease count |

`availMem` explicitly is not an absolute allocation guarantee. Android's documentation notes that a significant part of the reported available value may be in use and needed for the system to run well. PSS is a separate process metric and is approximate. Preserve measured OS headroom rather than treating all reported available RAM as safe to allocate. citeturn242872search4turn981718search0turn981718search1

The `Build.SUPPORTED_ABIS` field is the supported-ABI source; Android marks the older `CPU_ABI`/`CPU_ABI2` fields deprecated. Thermal status polling and listeners are available on API 29+. citeturn254233search0turn242872search0

## 4. Required model registry fields

Every model manifest record must include:

- Stable artifact/model ID and immutable version/revision.
- Exact SHA-256 and file size.
- Model role (KWS, ASR, TTS, LLM, optional speaker personalization, screen understanding, embedding, reranker).
- License identifier, source URL, attribution and explicit legal-review status.
- Supported Android ABIs and runtime/API compatibility.
- Expected resident memory and measured peak additional allocation on the target phone.
- Runtime name/version, quantization/format, preprocessing contract and model-specific test suite.
- Locally imported/verified status and user-selected path reference (not a raw path in telemetry reports).

Do not mark an artifact installed merely because a name/path exists. Verify checksum before activation. Do not copy a model into another managed directory if a verified single copy can be referenced by URI or one canonical store. The adapter must protect local model paths from logs and diagnostics.

## 5. Thermal and workload policy

The reference policy uses conservative rules:

- `SEVERE`, `CRITICAL`, `EMERGENCY`, `SHUTDOWN`: deny new loads.
- `MODERATE`: deny background loads; interactive/wake work may be admitted only if all memory checks pass.
- `UNKNOWN`: deny background loads; interactive admission is controlled by a configuration switch. A product release should choose a conservative setting based on device tests.
- `LOW MEMORY`: deny all new loads regardless of thermal status.

These are admission rules, not thermal mitigation APIs. The Android adapter must listen for status changes and must unload/reduce work if the device moves into a state where the active workload is no longer safe. It must not spin/retry loads while blocked.

## 6. Device calibration procedure

After M010.2 and USB device inventory:

1. Record exact phone model, Android build/API, SoC, ABI list, advertised RAM if available, kernel-visible RAM, free storage, battery state, and OEM thermal behavior.
2. Record baseline `availMem`, `totalMem`, app PSS, thermal status, CPU load and battery condition while idle and during representative foreground/background activity.
3. For each candidate artifact separately, measure cold load peak, steady-state PSS/RSS where supported, inference peak, unload latency, post-unload residual memory, cold/warm latency and thermal change.
4. Repeat enough times to identify variance and worst credible peak; do not use the mean as the only memory budget.
5. Choose `minimumSystemReserveBytes`, `minimumAvailableAfterLoadBytes` and `maximumPeakAdditionalBytes` from measured safety margins, not generic phone-class assumptions.
6. Test model switching, low-memory callbacks, process death, OOM/native allocation failure, thermal rises and repeated load/unload cycles.
7. Confirm local-only model operation in airplane mode and verify that no network request occurs.

Do not use virtual RAM expansion as physical RAM evidence. Do not select a model before hardware discovery. Do not assume `fileBytes` equals resident or peak memory. Model size on disk is not a safe predictor of peak allocation.

## 7. Acceptance criteria

M013 cannot pass on pure unit tests. It requires the real resource coordinator integrated with the recovered app, one canonical artifact registry, exact checksums/licenses, measured device thresholds, no duplicate runtime copies, serialized inference, load/unload and failure recovery tests, low-memory/thermal behavior, and airplane-mode inference using approved local artifacts.

## 8. Current implementation status

- Pure Kotlin/JVM model admission reference: 34/34 self-test cases, 56 assertions PASS.
- Android telemetry adapter: not implemented.
- Model registry/runtime lifecycle manager: not implemented in the authentic app.
- Actual model artifact selection: NONE.
- Realme benchmarks and memory reserve calibration: NOT RUN.
- M013 application milestone: INCOMPLETE.

## 9. Official sources

- `ActivityManager.MemoryInfo` (`availMem`, `totalMem`, `lowMemory`): https://developer.android.com/reference/android/app/ActivityManager.MemoryInfo
- Android process memory metrics (RSS/PSS/USS): https://developer.android.com/topic/performance/memory/metrics
- `Debug.getPss()`: https://developer.android.com/reference/android/os/Debug#getPss()
- `PowerManager` thermal status and listeners: https://developer.android.com/reference/android/os/PowerManager
- `Build.SUPPORTED_ABIS`: https://developer.android.com/reference/android/os/Build#SUPPORTED_ABIS
