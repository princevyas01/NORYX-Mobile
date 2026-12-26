# NORYX Bundled Offline Models Manifest

This report documents the 7 offline models staged under `android/app/src/main/assets/bundled_models/` (gitignored via `.gitignore`) for the self-contained English-only voice upgrade of NORYX Android APK. The existing finetuned LLM (`noryx-qwen2.5-0.5b-q4_k_m.gguf`) and `ml/trained_artifacts/` were left completely untouched. Both Colab output archives (`ml/noryx_voice_models.zip` and `ml/noryx_robust_voice_models.zip`) passed CRC and `SHA256SUMS.txt` verification prior to extraction.

- **Bundle version:** `2026-12-26.1` (replaces `2026-12-25.1` multilingual ASR/TTS set)
- **Asset manifest:** `android/app/src/main/assets/bundled_models/manifest.json` (`124,581` bytes; copied at runtime to `filesDir/models/.bundled_manifest.json`)
- **Total models:** `7`
- **Total files:** `373` (raw model & runtime files only; no per-role `manifest.json` files inside `bundled_models/`)
- **Total payload size:** `901,244,382` bytes (**`859.49 MiB`**)
- **Install root on Android:** `context.filesDir` (matches Flutter `path_provider` `getApplicationSupportDirectory()`)

## 1. Bundled Model Summary

| Role | Model ID | Name | Files | Staged Bytes | Size (MiB) | Target Path (`filesDir/...`) | Source | License |
| --- | --- | --- | ---: | ---: | ---: | --- | --- | --- |
| `llm` | `noryx-qwen2.5-0.5b-q4km-finetuned` | NORYX Qwen2.5 0.5B Finetuned (SFT+DPO, Q4_K_M) | 1 | `397,813,184` | 379.38 | `models/llm/noryx-qwen2.5-0.5b-q4_k_m.gguf` | Untouched existing trained artifact | Apache-2.0 (base Qwen2.5-0.5B-Instruct) |
| `kws` | `kws-gigaspeech-3.3m` | Zipformer2 GigaSpeech 3.3M (EN, Cold-Robust KWS) | 5 | `5,254,248` | 5.01 | `models/kws/active/` | Base KWS + 23-line `kws_robust/keywords_hey_noryx_robust.txt` | Apache-2.0 (k2-fsa/sherpa-onnx) |
| `vad` | `vad-silero-fp32` | Silero VAD (FP32) | 1 | `643,854` | 0.61 | `models/vad/silero_vad.onnx` | Untouched existing verified asset | MIT (Silero / sherpa-onnx) |
| `asr` | `asr-moonshine-base-en-quantized` | Moonshine Base EN (quantized, default) | 3 | `141,300,566` | 134.75 | `models/asr/asr-moonshine-base-en-quantized/` | `noryx_voice_models.zip` (`asr_moonshine_base_en/`) | MIT (Useful Sensors Moonshine / sherpa-onnx) |
| `asr` | `asr-whisper-base-en-robust-int8` | Whisper Base EN Cold/Noisy (int8) | 3 | `160,597,336` | 153.16 | `models/asr/asr-whisper-base-en-robust-int8/` | `noryx_robust_voice_models.zip` (`asr_whisper_robust_en/`) | MIT (OpenAI Whisper / sherpa-onnx) |
| `tts` | `tts-kokoro-v1-en-int8` | Kokoro v1.0 EN (int8, natural) | 359 | `166,353,519` | 158.65 | `models/tts/tts-kokoro-v1-en-int8/` | `noryx_voice_models.zip` (`tts_kokoro_v1_en/` + 14 custom NORYX Misaki words) | Apache-2.0 (Kokoro / sherpa-onnx) |
| `speaker` | `speaker-wespeaker-campplus-en` | WeSpeaker VoxCeleb CAM++ (16 kHz) | 1 | `29,281,675` | 27.93 | `models/speaker/wespeaker_en_voxceleb_CAM__.onnx` | Untouched existing verified asset | Apache-2.0 (WeSpeaker / sherpa-onnx) |
| **Total** | **7 models** | — | **373** | **`901,244,382`** | **859.49** | — | — | — |

Retired in `2026-12-26.1` (English-only voice upgrade): `asr-whisper-base-int8`, `tts-kokoro-en-int8` (v0.19), and `tts-piper-hi-rohan-int8`.

## 2. Key File SHA-256 Checksums

All 373 files (including `espeak-ng-data/` with 355 files) carry exact `sizeBytes` and `sha256` entries in `bundled_models/manifest.json`.

| `targetRelPath` | Size (bytes) | SHA-256 |
| --- | ---: | --- |
| `models/llm/noryx-qwen2.5-0.5b-q4_k_m.gguf` | `397813184` | `5809119d23f30f30a7254fe9f6dcb41b7dee2e51bb236048ec6a59dd9056e7b7` |
| `models/kws/active/encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx` | `4807159` | `1e721676515bcd42a186979733981213c66c80db680e1cc582dfedf3be76e678` |
| `models/kws/active/decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx` | `277985` | `e40ff43297abe815e8898494c17e71bba2152d9d40fa3eb803f75d0f7533329a` |
| `models/kws/active/joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx` | `163380` | `eae9da0c7e1e6c6a3f4cc42d167899c388f6c6701b94cb96320e4f55df79624c` |
| `models/kws/active/tokens.txt` | `5006` | `fd2ded4050a55d2b1578870ba8697d02371980217806b7558bd0a5cc60f3ba53` |
| `models/kws/active/keywords.txt` | `718` | `90e0354a26ee951109b2b00c83b665affb17b5378b79cb9cd6c65e587857c6aa` |
| `models/vad/silero_vad.onnx` | `643854` | `9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6` |
| `models/asr/asr-moonshine-base-en-quantized/encoder_model.ort` | `31326816` | `7c66495948d0d08ec1af454cd4b5514862ae6511e94712a60e6d83eaec8dc8cf` |
| `models/asr/asr-moonshine-base-en-quantized/decoder_model_merged.ort` | `109424400` | `d9d7b333af34bc552580576ddcf248a1c6c839e0d3b43b09afb9376ed009899d` |
| `models/asr/asr-moonshine-base-en-quantized/tokens.txt` | `549350` | `2870d843e14c1e187bf1913a521562a63b53933814bd7f2145120468f494a049` |
| `models/asr/asr-whisper-base-en-robust-int8/base.en-encoder.int8.onnx` | `29104806` | `3ba4541f45769941190870eb088904e9ff82e8b7448b0aa00eacb7f5be6569ce` |
| `models/asr/asr-whisper-base-en-robust-int8/base.en-decoder.int8.onnx` | `130656976` | `c6a38300613ec4af49f3d80d265123f5945dd47736cd7872f23e254519ea1147` |
| `models/asr/asr-whisper-base-en-robust-int8/base.en-tokens.txt` | `835554` | `306cd27f03c1a714eca7108e03d66b7dc042abe8c258b44c199a7ed9838dd930` |
| `models/tts/tts-kokoro-v1-en-int8/model.int8.onnx` | `114202993` | `75635ea3b85a32d00094dcdd61a258aba87c160f7c264c304a7b3ae9d734195e` |
| `models/tts/tts-kokoro-v1-en-int8/voices.bin` | `28200960` | `1c5a5b983d3d50d8586d437a51f3faa2da7919ce76a013c081e65671a3447c29` |
| `models/tts/tts-kokoro-v1-en-int8/tokens.txt` | `687` | `6ebb6bb288f20f3ae8d004d3c2ca27697da27c037d75e81a60e2a6a663f95425` |
| `models/tts/tts-kokoro-v1-en-int8/lexicon-us-en.txt` | `5957228` | `7a73cb4160966d6a140fd09bf43197d8cca06fc78aa4a5f5437bec1f81cd27c4` |
| `models/speaker/wespeaker_en_voxceleb_CAM__.onnx` | `29281675` | `00eddc01af58afef93d870df1138e41711619b4b7c1c505b48106ee003daa833` |

## 3. Colab Benchmark Summary (From Archive JSONs)

- **Clean ASR (`noryx_voice_models.zip`, 30 `libri_clean` clips in `sherpa-onnx` CPU):**
  - `moonshine-base-en-quantized` (**default**): WER `0.0045` (`0.45%`), mean `440.7 ms`, p95 `698.0 ms`, RTF `0.1003`.
  - `moonshine-tiny-en-quantized` (not bundled): WER `0.0336`, mean `287.5 ms`.
  - `whisper_base_en_noryx_int8` (not bundled): WER `0.0380`, mean `1,113.3 ms`.
- **Cold / Blocked-Nose & Noisy ASR (`noryx_robust_voice_models.zip`, `openai/whisper-base.en`, `3,120` train clips):**
  - HF stock → finetuned: `cold_blocked_nose` `0.2475` → `0.1617`, `overall` `0.1149` → `0.0969`, `libri_clean` `0.0448` → `0.0553`, `noisy_distant_room` `0.0758` → `0.0878`.
  - Exported `sherpa-onnx` INT8 (**selectable Cold/Noisy Mode**): `cold_blocked_nose` `0.2036`, `overall` `0.1149`, `libri_clean` `0.0613`, `noisy_distant_room` `0.0978`, mean `1,494.4 ms`.
- **TTS (`noryx_voice_models.zip`, Kokoro v1.0 INT8 English-only):**
  - Recommended voice: `af_heart` (`sid=3`, `speed=1.08`), selectable chips in Model Manager (`Heart: 3`, `Bella: 2`, `Sarah: 9`, `Michael: 16`, `George: 26`).
  - Colab CPU chunking measurement: first-sentence chunk `3.864s` vs full reply `7.972s`.
  - Pack `lexicon-gb-en.txt` (`6.37 MB`) and `voice_recommendation.json` omitted to keep bundle size lean; 14 token-verified Misaki entries (`noryx`, `norix`, `spinwave`, `whatsapp`, `gmail`, `wifi`, `realme`, `qwen`, `rmx`, `mummyji`, `papaji`, `didi`, `bhai`, `kesariya`) appended to `lexicon-us-en.txt` (`wi-fi` and `aunty` were already present).

## 4. Honest Caveats & Safety Invariants

1. **Piper fine-tune failed in Colab:** `piper_tts.train fit` exited with code `1` (`eval_tts_benchmark.json`); no Piper `.onnx` was produced, so Kokoro v1.0 INT8 (`af_heart`) is the sole bundled neural voice.
2. **Speaker cold benchmark empty:** `eval_speaker_cold_benchmark.json` in `noryx_robust_voice_models.zip` was `[]`; `wespeaker_en_voxceleb_CAM__.onnx` remains unchanged and personalization-only (never grants auth).
3. **LLM confirmation/safety gates:** `ActionSecurityService` / `ActionRouter` remain hard-enforced regardless of model JSON (`call_confirmation_flag_rate = 0.9279`, `safety_refusal_rate = 0.8333` in `FINETUNED_MODEL_REPORT.md`).
4. **Deferred `noryx_intent_int8.onnx`:** Remains in `ml/trained_artifacts/intent_onnx/` and is NOT bundled into the APK.
5. **Privacy invariant:** Gemini API stays locked off while wake-word listening, voice capture, or call confirmation is active.
