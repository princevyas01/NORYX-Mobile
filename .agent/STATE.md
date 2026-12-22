# NORYX Mobile — Authoritative Project State

**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Canonical Workspace:** `E:\noryx\NORYX_WORK\canonical`  
**Git Branch:** `integration/m0102-m017-completion`  
**Physical Device Verified:** `realme RMX3853` (`RE606FL1`, Android `16` / API `36`, `SM7675`, `arm64-v8a`, ~7.14 GiB RAM)  
**Updated:** 2026-12-22T08:36+05:30

## Verified Host, Build & On-Device Status

- `flutter analyze`: **0 errors, 0 warnings** (21 info lints)
- `flutter test`: **167/167 passed** (including all-role catalog, HTTPS mirrors, `tar.bz2` extraction, and path-traversal rejection)
- Overlay v1.6.1 contract tests: **243/243 passed**
- `app-release.apk` (full release with `NoryxAccessibilityService` properly bound via `BIND_ACCESSIBILITY_SERVICE`): `126,424,767` B (`arm64-v8a`) · `v2+v3` RSA-4096 verified · 16 KB `zipalign` OK · SHA-256 `665CCFB9E53EF7D042BAE37C01A703A9AF2D295D6A5D5F6D765080D0E019E48E`
- `app-diagnostic-no-accessibility.apk` (isolated diagnostic variant, **INSTALLED on `e5faa267`**): `126,424,767` B (`arm64-v8a`) · `v2+v3` RSA-4096 verified · 16 KB `zipalign` OK · SHA-256 `78EDF31A9883E1F7CEE0C88257716E684142461F1EE53C25956E77E5AEB986AA`
- **Live install & launch verified on `e5faa267`:** `adb install -r` → `Success`; cold start `449 ms`; Impeller Vulkan active; zero crashes/ANRs.

## Key Changes (2026-12-22)

1. **Root-caused "not connecting and downloading again and again":**
   - `qwen2.5-0.5b-instruct-q4_k_m.gguf` was **already downloaded and connected** on the RMX3853, but the old catalog card unconditionally displayed `Download & Connect` with no `CONNECTED` / `DOWNLOADED` / `Connect` / `Delete` state and placed the status banner off-screen below the catalog.
   - `Assistant` tab also had no connected-model indicator, and `noryx_app.dart` logged spurious `local_llm_generation_stop_requested (generationActive:false)` entries on every pause.
2. **All-role in-app HTTPS model downloader (no manual import required in primary UI):**
   - Added `archive: 4.7.1` (`BZip2Decoder` + `TarDecoder` streaming inside `Isolate.run` with zip-slip, symlink, hardlink, byte-limit, and file-count guards).
   - Added verified HTTPS URLs and official SHA-256 digests across **all 6 roles** in `lib/core/models/recommended_model_catalog.dart`:
     - **LLM:** Qwen2.5 0.5B, 1.5B, 3B Instruct Q4_K_M (Hugging Face primary + verified ModelScope HTTPS mirror fallback + custom HTTPS link).
     - **Wake Word (`kws`):** `sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01-mobile.tar.bz2` (14.9 MiB, auto-extracts exact 5 files, validates via `KwsModelPack.inspect()`, auto-connects to Security Centre).
     - **VAD (`vad`):** `silero_vad.int8.onnx` (208 KiB) & `silero_vad.onnx` (629 KiB).
     - **ASR (`asr`):** `sherpa-onnx-whisper-tiny` & `whisper-base` multilingual (EN/HI/MR/Hinglish, extracts `int8` encoder/decoder + tokens only).
     - **TTS (`tts`):** Piper EN Amy, Piper HI Rohan, Piper HI Priyamvada (`int8`), Kokoro EN v0.19 (`int8`). Transparently notes no official Marathi Piper TTS exists yet in `sherpa-onnx`.
     - **Owner Voice (`speaker`):** WeSpeaker VoxCeleb CAM++, 3D-Speaker CAM++ ZH/EN, 3D-Speaker ERes2Net EN (atomic single-file replacement validated by `SpeakerModelPack.inspect()`; personalization only, NOT auth).
3. **Caught Flutter Gradle artifact collision:** `flutter-apk/app-release.apk` is overwritten when building `diagNoAccessibility`. Always copy full release from `build/app/outputs/apk/release/app-release.apk` and verify `apkanalyzer manifest print`.
4. **Live UI verified (`v3_home.png`, `v3_models_top.png`, `v3_models_llm.png`, `v3_models_roles.png`, `v3_models_roles2.png`, `v3_assistant.png`):**
   - `CONNECTED MODELS` card shows green checkmark `qwen2.5-0.5b-instruct-q4_k_m.gguf` (on-demand, 0 MB RAM while idle).
   - `HARDWARE & GPU BUDGET` displays `realme RMX3853`, `SM7675`, `arm64-v8a`, `7.14 GiB` RAM, `3.04 GiB` avail, `OpenGL ES 3.2`, `Vulkan Level 1 + compute (CPU-only)`.
   - `Assistant` tab shows green `Local LLM connected: qwen2.5-0.5b-instruct-q4_k... >` banner.

## Known Remaining Gaps (Be Honest!)

1. **Voice runtime wiring:** KWS diagnostic (`SherpaKwsWorker`) and local CPU LLM (`llama_flutter_android`) are wired; **VAD / Whisper ASR / Piper-Kokoro TTS / Speaker embedding extraction** are **NOT yet attached to live inference** (`NoryxSpeakerHooks.embeddingEngine`, `NoryxVoiceRuntimeRegistry.factory`). Downloading those models stores & SHA-256-verifies them ready for runtime integration.
2. **Cosmetic layout wrap:** `"Inference backend"` label in `ModelsScreen._runtimeCard()` wraps awkwardly beside the wide CPU dropdown (`v3_models_llm.png`).
3. **Live Qwen2.5 0.5B chat prompt:** Not yet observed to completion (user switched screens during automated tap test).
4. **Dual SQLite DBs:** `noryx_local.db` (Flutter `sqflite`) and `noryx_workspace.db` (native `SQLiteOpenHelper`) remain separate.
5. **Gmail OAuth:** Requires user's Google Cloud Android OAuth client + SHA-1 (`86:19:58:d1:b6:0a:9b:a5:c8:ba:27:0a:f3:f9:8a:05:ac:66b3:9b`).
6. **Full `app-release.apk` install:** Requires user tapping **Allow** on ColorOS `InstallGuideActivity` prompt (Play Protect already returned `VERIFICATION_ALLOW`).
