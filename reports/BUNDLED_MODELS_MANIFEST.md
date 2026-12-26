# NORYX Bundled Offline Models Manifest

This report documents the 7 offline models staged under `android/app/src/main/assets/bundled_models/` (gitignored via `.gitignore`) for the self-contained English-only voice upgrade of NORYX Android APK. The existing finetuned LLM (`noryx-qwen2.5-0.5b-q4_k_m.gguf`) and `ml/trained_artifacts/` were left completely untouched. All Colab output archives (`ml/noryx_voice_models.zip`, `ml/noryx_robust_voice_models.zip`, and `ml/noryx_accent_fast_voice_models.zip`) passed CRC and `SHA256SUMS.txt` verification prior to extraction (`379/379` checked, `0` failed on the accent bundle).

- **Bundle version:** `2026-12-26.2` (replaces `2026-12-26.1`; swaps `asr-whisper-base-en-robust-int8` for `asr-whisper-distil-small-en-int8` as default ASR)
- **Asset manifest:** `android/app/src/main/assets/bundled_models/manifest.json` (copied at runtime to `filesDir/models/.bundled_manifest.json`)
- **Total models:** `7`
- **Total files:** `373` (raw model & runtime files only; no per-role `manifest.json` files inside `bundled_models/`)
- **Total payload size:** `1,039,523,128` bytes (**`991.37 MiB`**)
- **Install root on Android:** `context.filesDir` (matches Flutter `path_provider` `getApplicationSupportDirectory()`)

## 1. Bundled Model Summary

| Role | Model ID | Name | Files | Staged Bytes | Size (MiB) | Target Path (`filesDir/...`) | Source | License |
| --- | --- | --- | ---: | ---: | ---: | --- | --- | --- |
| `llm` | `noryx-qwen2.5-0.5b-q4km-finetuned` | NORYX Qwen2.5 0.5B Finetuned (SFT+DPO, Q4_K_M) | 1 | `397,813,184` | 379.38 | `models/llm/noryx-qwen2.5-0.5b-q4_k_m.gguf` | Untouched existing trained artifact | Apache-2.0 (base Qwen2.5-0.5B-Instruct) |
| `kws` | `kws-gigaspeech-3.3m` | Zipformer2 GigaSpeech 3.3M (EN, Cold-Robust KWS) | 5 | `5,254,248` | 5.01 | `models/kws/active/` | Base KWS + 23-line `kws_robust/keywords_hey_noryx_robust.txt` | Apache-2.0 (k2-fsa/sherpa-onnx) |
| `vad` | `vad-silero-fp32` | Silero VAD (FP32) | 1 | `643,854` | 0.61 | `models/vad/silero_vad.onnx` | Untouched existing verified asset | MIT (Silero / sherpa-onnx) |
| `asr` | `asr-whisper-distil-small-en-int8` | Whisper Distil-Small EN (int8, Accent-Best Default) | 3 | `298,876,082` | 285.03 | `models/asr/asr-whisper-distil-small-en-int8/` | `noryx_accent_fast_voice_models.zip` (`asr_winner/`) | MIT (Hugging Face Distil-Whisper / OpenAI / sherpa-onnx) |
| `asr` | `asr-moonshine-base-en-quantized` | Moonshine Base EN (quantized, Fast Clean Mode) | 3 | `141,300,566` | 134.75 | `models/asr/asr-moonshine-base-en-quantized/` | `noryx_voice_models.zip` (`asr_moonshine_base_en/`) | MIT (Useful Sensors Moonshine / sherpa-onnx) |
| `tts` | `tts-kokoro-v1-en-int8` | Kokoro v1.0 EN (int8, natural) | 359 | `166,353,519` | 158.65 | `models/tts/tts-kokoro-v1-en-int8/` | `noryx_voice_models.zip` (`tts_kokoro_v1_en/` + 14 custom NORYX Misaki words) | Apache-2.0 (Kokoro / sherpa-onnx) |
| `speaker` | `speaker-wespeaker-campplus-en` | WeSpeaker VoxCeleb CAM++ (16 kHz) | 1 | `29,281,675` | 27.93 | `models/speaker/wespeaker_en_voxceleb_CAM__.onnx` | Untouched existing verified asset | Apache-2.0 (WeSpeaker / sherpa-onnx) |
| **Total** | **7 models** | — | **373** | **`1,039,523,128`** | **991.37** | — | — | — |

Retired IDs:
- `2026-12-26.2`: `asr-whisper-base-en-robust-int8` (outperformed by `asr-whisper-distil-small-en-int8` on clean, real Indian/South-Asian accent, and noisy splits)
- `2026-12-26.1`: `asr-whisper-base-int8`, `tts-kokoro-en-int8` (v0.19), `tts-piper-hi-rohan-int8`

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
| `models/asr/asr-whisper-distil-small-en-int8/distil-small.en-encoder.int8.onnx` | `102961431` | `397a76d2308c2c1ec91a4ecc12f20fede69bb17be41a1cef050993520328beca` |
| `models/asr/asr-whisper-distil-small-en-int8/distil-small.en-decoder.int8.onnx` | `195079097` | `3074092bca078786ecda9c9e88449f14e9ebde1d60be4d41de8cacda55e065e` |
| `models/asr/asr-whisper-distil-small-en-int8/distil-small.en-tokens.txt` | `835554` | `306cd27f03c1a714eca7108e03d66b7dc042abe8c258b44c199a7ed9838dd930` |
| `models/asr/asr-moonshine-base-en-quantized/encoder_model.ort` | `31326816` | `7c66495948d0d08ec1af454cd4b5514862ae6511e94712a60e6d83eaec8dc8cf` |
| `models/asr/asr-moonshine-base-en-quantized/decoder_model_merged.ort` | `109424400` | `d9d7b333af34bc552580576ddcf248a1c6c839e0d3b43b09afb9376ed009899d` |
| `models/asr/asr-moonshine-base-en-quantized/tokens.txt` | `549350` | `2870d843e14c1e187bf1913a521562a63b53933814bd7f2145120468f494a049` |
| `models/tts/tts-kokoro-v1-en-int8/model.int8.onnx` | `114202993` | `75635ea3b85a32d00094dcdd61a258aba87c160f7c264c304a7b3ae9d734195e` |
| `models/tts/tts-kokoro-v1-en-int8/voices.bin` | `28200960` | `1c5a5b983d3d50d8586d437a51f3faa2da7919ce76a013c081e65671a3447c29` |
| `models/tts/tts-kokoro-v1-en-int8/tokens.txt` | `687` | `6ebb6bb288f20f3ae8d004d3c2ca27697da27c037d75e81a60e2a6a663f95425` |
| `models/tts/tts-kokoro-v1-en-int8/lexicon-us-en.txt` | `5957228` | `7a73cb4160966d6a140fd09bf43197d8cca06fc78aa4a5f5437bec1f81cd27c4` |
| `models/speaker/wespeaker_en_voxceleb_CAM__.onnx` | `29281675` | `00eddc01af58afef93d870df1138e41711619b4b7c1c505b48106ee003daa833` |

## 3. Colab Benchmark Summary (`noryx_accent_fast_voice_models.zip`, Run `20261226_122025_7941ae`)

Speaker-disjoint evaluation across `360` held-out clips (`120` `test_clean`, `120` `test_accent_real` from South-Asian EdAcc + VoxPopuli, `120` `test_noisy`; Colab T4 Xeon `2` CPU threads):

| ASR Model | Clean WER | Real Accent WER | Noisy WER | Overall WER | Mean CPU | RTF | Size (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **`whisper-distil-small.en-int8` (new default)** | **4.33%** | **16.76%** | **13.45%** | **11.27%** | 2,985.7 ms | 0.493 | 285.03 |
| `moonshine-base-en-quantized` (fast mode) | 2.96% | 23.29% | 20.32% | 15.09% | 924.9 ms | 0.153 | 134.75 |
| `whisper-base.en-int8` (stock) | 4.59% | 23.86% | 16.63% | 14.69% | 1,772.7 ms | 0.293 | 153.18 |
| `whisper-base.en-ft-int8` (rejected by gate) | 13.38% | 23.77% | 21.71% | 19.41% | 1,980.4 ms | 0.327 | 153.16 |
| `moonshine-tiny-en-quantized` | 5.08% | 33.09% | 24.85% | 20.48% | 406.6 ms | 0.067 | 42.19 |
| `sense-voice-small-int8` | 14.66% | 45.75% | 31.37% | 30.10% | 756.5 ms | 0.125 | 226.43 |

- **Automatic promotion gate:** Rejected `whisper-base.en-ft-int8` (`test_clean` regressed `+8.79 pp`, `4.59% → 13.38%`) and promoted `whisper-distil-small.en-int8` (`-6.53 pp` real accent and `-6.87 pp` noisy vs Moonshine Base EN).
- **TTS (`eval_fast_tts.json`):** Only `kokoro-v1_0-int8-af_heart` produced valid audio (`rtf_cpu = 2.8452` on 2-core Colab CPU, `model.int8.onnx` / `voices.bin` / `tokens.txt` SHA-256 identical to the already-staged pack). Kept the staged `tts-kokoro-v1-en-int8` copy because its `lexicon-us-en.txt` already carries the 14 custom NORYX Misaki entries.

## 4. Honest Caveats & Safety Invariants

1. **TTS Cell 7 non-Kokoro candidates failed in Colab:** All 10 Matcha/Kitten/Piper sample WAVs in `tts_samples/` were 44-byte empty headers; no faster neural TTS passed into `eval_fast_tts.json`, so Kokoro v1.0 INT8 (`af_heart`, `numThreads: 3`, `180s` warm TTL, 90-char chunking) remains the default natural voice, with strictly offline Android TTS available as an opt-in fast toggle in Model Manager.
2. **No personal voice clips uploaded in this run:** `user_clips_uploaded` was `false`; `train_total = 4,211` (`12.33` hrs, `edacc_south_asian = 325` clips / `0.36` hrs).
3. **LLM confirmation/safety gates:** `ActionSecurityService` / `ActionRouter` remain hard-enforced regardless of model JSON.
4. **Deferred `noryx_intent_int8.onnx`:** Remains in `ml/trained_artifacts/intent_onnx/` and is NOT bundled into the APK.
5. **Privacy invariant:** Gemini API stays locked off while wake-word listening, voice capture, or call confirmation is active.
