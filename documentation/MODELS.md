# Model assets and licensing

No model weights are bundled in this source milestone.

Candidate stack under evaluation:

- KWS: sherpa-onnx keyword spotting models.
- VAD: Silero VAD supported by sherpa-onnx.
- ASR: compact streaming Zipformer or other tested offline ASR.
- Speaker verification: a sherpa-onnx compatible speaker embedding model with documented evaluation thresholds.
- TTS: sherpa-onnx compatible neural TTS model; test English pronunciation and latency on target phone before selection.
- LLM: quantized GGUF with llama.cpp via `llama_flutter_android`.

Before importing a model, record the model card, repository URL, exact revision, weight checksum, license, attribution requirements, supported sample rate, feature configuration, required companion files and device memory requirements. The user-provided model manager only hashes imported files; it does not certify these properties.

Select model sizes only after obtaining the physical handset's actual ABI, Android-reported kernel-accessible system RAM, free storage and thermal behavior. Android virtual RAM extensions are not treated as system RAM available to the kernel.


## Milestone 005: local GGUF runtime admission

The Model Manager reads a bounded GGUF v2/v3 metadata header (maximum 64 MiB) to display architecture, identity, declared license fields, context/attention metadata and the dominant tensor type. It does not parse tensor descriptors or prove that the complete file is a valid runnable model. SHA-256 verifies that an imported file has not changed since NORYX recorded it; it does not establish provenance, quality or redistribution rights.

Before loading, the runtime rechecks the imported-file hash, GGUF header and fresh Android-reported kernel-accessible/available system memory, low-memory threshold, low-memory flag, ABI, thermal state and context budget. It estimates weights as 1.2x file size, estimates a single-sequence F16 KV cache from GGUF metadata, adds 384 MiB runtime overhead, and preserves the largest of 1.25 GiB, 20% of Android-reported kernel-accessible system RAM and Android's low-memory threshold. These constants are conservative admission heuristics, not empirical upper bounds. A passing admission can still fail during native allocation.

The runtime uses CPU-only inference, chooses at most four CPU threads while leaving one process-visible core free, lowers automatic thread use under moderate thermal state, checks resource telemetry periodically during generation and unloads the model after each response or error. It unloads on app backgrounding and Android memory-pressure notifications. A timed-out native load cannot be cancelled through the current plugin API; NORYX retains ownership and blocks another native load until that operation settles. If it remains unsettled for ten minutes, force-close/reopen is the documented recovery.

`llama_flutter_android` is pinned exactly to 0.2.6 and remains provisional. Its 0.2.6 changelog states that `GGML_VULKAN` is compiled into the native `.so` and adds `detectGpu()`; it also reports fixes to disposal during active generation and stream termination/token ordering. Pub.dev marks the uploader unverified. This publisher statement is not independent proof that the resolved `.so` has the expected symbols/ABIs or that Vulkan works well on the target realme. No GPU offload is enabled until the artifact is inspected and handset benchmarks show a correctness/performance benefit without memory, thermal or battery regressions. Alternative `llamadart` 0.32.0 was researched but not adopted because it adds another native-runtime distribution/build-hook surface before the current integration has passed a reproducible build and device test.

No model weights are bundled. No physical device data is known. Flutter compile, Dart tests, native model load, token generation, memory guard, thermal behavior and performance on the realme phone remain unverified until the Windows/ADB build gate is completed.
