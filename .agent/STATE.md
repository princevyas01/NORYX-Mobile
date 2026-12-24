# NORYX Mobile — Authoritative Project State

**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Canonical Workspace:** `E:\noryx\NORYX_WORK\canonical`  
**Git Branch:** `integration/m0102-m017-completion`  
**Updated:** 2026-12-22T22:48+05:30

## Verified Host, Binary & Install Status

- `flutter analyze --no-fatal-infos`: **0 errors, 0 warnings** (20 info lints; `packages/**` excluded from root analyzer).
- `flutter test`: **184/184 passed** (includes `v8_runtime_fixes_test.dart`, `v8_ui_smoke_test.dart`, `action_router_security_test.dart`, `local_runtime_test.dart`).
- **ARM64 SIMD binary verification (`llvm-objdump` on `libggml-cpu-android_armv8.6_1.so`, `668 KB` stripped):**
  - `SDOT`: **`699`** (was **`0`**)
  - `SMMLA`: **`158`** (was **`0`**)
  - `FMLA_FP16`: **`8`** (was **`0`**)
  - Plus runtime-dispatched fallback variants `android_armv8.0_1`, `android_armv8.2_1`, `android_armv8.2_2` selected via `getauxval()` + `ggml_backend_load()` by SONAME (safe with `extractNativeLibs="false"`).
- **Artifacts (`E:\noryx\NORYX_FINAL\checksums\SHA256SUMS.txt`):**
  - `artifacts/app-release.apk` (`128,628,210` B, `za=0`, `acc=1`, `mainQ=2`, SHA-256 `8a734784c218264606c5aabe072f854c072db94a21371077ad86551faaec3d22`)
  - `artifacts/app-diagnostic-no-accessibility.apk` (`129,174,870` B, `za=0`, `acc=0`, `mainQ=2`, **installed via `adb install -r` → `INSTALL_RC=0`**, SHA-256 `4880b8063a84b89e0e58a4532c6e8bf847c6525d511fdbd8acced73a56073f95`)
  - `NORYX_MOBILE_FLUTTER_INTEGRATED_SOURCE.zip` (`1,864` files, `6,859,132` B, secret-free, SHA-256 `f4119dae3c165d79003998061fb84b3a1b90ea942e6fec1386e506f81d9a17af`)

## Key Engineering Fixes Completed

1. **90s+ `"Loading local model..."` freeze root-caused & fixed:** Live `ps -T` on RMX3853 showed `DartWorker` pinned at 100% CPU inside pure-Dart `package:crypto` SHA-256 hashing the `491 MB` Qwen GGUF (`~4–5 MB/s`) before `LlamaJNI` ever started. Replaced with native Android hardware-accelerated `MessageDigest.getInstance("SHA-256")` (`MainActivity.kt` `sha256File`, canonical app-private path check, 1 MiB buffer).
2. **Vendored `packages/llama_flutter_android` (`dependency_overrides`):** Enabled `GGML_BACKEND_DL=ON` + `GGML_CPU_ALL_VARIANTS=ON` (4 universal Android ARMv8.x variants), disabled `GGML_OPENMP=OFF` and `GGML_LLAMAFILE=OFF`, enabled `use_mmap=true` and `LLAMA_FLASH_ATTN_TYPE_AUTO`, fixed the `g_n_past` KV-cache leak with **prefix-matched KV cache reuse**, and removed per-token logcat spam (replaced with 1 `perf:` summary line).
3. **Any-app fuzzy launcher + flexible scripts (`<2 ms`, zero LLM):** Added standard `ACTION_MAIN`/`CATEGORY_LAUNCHER` `<queries>` intent + `launchAppByName()` with Levenshtein typo matching in `MainActivity.kt`, plus repeated English/Hinglish/Marathi filler stripping and `_rewriteFlexibleIntent()` in `ActionRouter` (`morning briefing`, `check ram`, `check storage`, `battery`, `time`, `date`, `sleep mode`, `open <any app>`, `play <song>`, `call <contact>` w/ confirmation, `torch`, notes, settings, screen read). Documented in `documentation/VOICE_COMMANDS.md`.
4. **Hard Gemini privacy shutdown:** Added `GeminiService._privateScopeDepth` + `externalPrivacyLock` + `runWithPrivacyLock()` so Gemini refuses to even read the stored API key while continuous `"Hey NORYX"` listening, voice capture, call confirmation, or any app/device script is active.
5. **Fast ASR, Silero VAD, parallel speaker+ASR, streaming TTS:** Added verified `Moonshine Tiny EN` (`29.8 MB`) and `SenseVoice Small INT8` (`165.8 MB`) to Model Manager catalog, Silero VAD denoising inside `_WarmAsrWorker`, tighter endpointing (`520 ms` silence / `650 ms` min speech), concurrent `Future.wait` owner-voice + ASR (aborting before action/LLM if owner check fails), Whisper `language` hint (`'en'` default), live token streaming (`ChatScreen` + `NoryxVoiceAssistantService` sentence-by-sentence TTS queue), and stopped `ChatScreen._send()` from unloading Qwen after deterministic commands.
6. **Continuous listening preserved:** `stopOnWake: false` resumes `"Hey NORYX"` listening automatically after every spoken reply until stopped by the user.

## Honest Remaining Gaps

- **Live RMX3853 benchmark on final build pending USB reconnect:** `app-diagnostic-no-accessibility.apk` (`4880b806...`) installed cleanly (`INSTALL_RC=0`), but USB disconnected right before the live benchmark could capture `LlamaJNI: Loaded CPU backend variant: android_armv8.6_1`, exact `prefill_ms`/`tok/s`, `morning briefing`, and `launchAppByName` on-device.
- **No separate in-app custom macro editor UI yet:** Scripts are deterministic built-in handlers inside `ActionRouter`.
- **Gemini API key:** Never hardcoded; user enters their own key in **More → Gemini settings**.
- **SpinWave (`C:\music`), hardware-DSP hotword, Marathi Piper TTS, Gmail OAuth client ID:** Same external limitations documented previously.
