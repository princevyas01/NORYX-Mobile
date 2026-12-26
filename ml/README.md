# NORYX English-Only Voice Models Pipeline (Colab Pro)

Trains, benchmarks, auditions, and exports the **English-only voice models** — leaving your working finetuned LLM (`noryx-qwen2.5-0.5b-q4_k_m.gguf`) and `intent_onnx/` inside `ml/trained_artifacts/` **completely untouched**.

## What This Single Notebook Produces (`/content/noryx_voice_models.zip`)
1. **Transcriber / ASR (Fine-Tuned):** `openai/whisper-base.en` fine-tuned on real public Indian-English (`google/fleurs` `en_in`), clean studio English (`openslr/librispeech_asr` `clean`), and noisy/diverse English (`other`), exported via strict key/shape conversion and `dynamo=False` to `sherpa-onnx` INT8 (`base.en-encoder.int8.onnx`, `base.en-decoder.int8.onnx`, `base.en-tokens.txt`).
2. **Fast English ASR Benchmark:** `Moonshine base-en` & `Moonshine tiny-en` quantized (`sherpa-onnx` v2 `decoder=` API) benchmarked on the exact same 60 held-out WAVs for WER, mean/p95 ms, and CPU RTF.
3. **Speaker / TTS (Fine-Tuned):** `OHF-Voice/piper1-gpl` VITS English fine-tuned from `en_US-lessac-medium.ckpt` on clean expressive English speech (`ylacombe/expresso` single speaker, fallback `MikhailT/lj-speech`, or your own `/content/my_voice_dataset.zip`), quantized INT8 with embedded `sherpa-onnx` metadata, `tokens.txt`, and `espeak-ng-data/`.
4. **Speaker / TTS Flagship Upgrade:** `Kokoro v1.0 INT8` English-only lean pack with **both `data_dir` and `lexicon-us-en.txt`** (fixing the missing-`data_dir` prosody bug in NORYX), auditioning `af_heart` (`sid=3`), `af_bella` (`sid=2`), `af_sarah` (`sid=9`), `am_michael` (`sid=16`), and `bm_george` (`sid=26`) across `speed=1.0, 1.08, 1.15` with inline audio players.
5. **Compatibility Check:** Verifies English `Zipformer2 GigaSpeech 3.3M` KWS loads cleanly in `sherpa-onnx` (WeSpeaker CAM++ stays personalization-only, never security auth).

## How to Run in Colab Pro
1. Open `noryx_colab_finetune.ipynb`, select **A100 / L4 / T4 GPU** (NOT TPU), and click **Runtime → Run all**.
2. Cell 3 automatically prompts you to upload `noryx_voice_bundle.zip` (or pre-upload it to `/content/noryx_voice_bundle.zip`). It extracts into `/content/noryx_voice_ml` so it never mixes with any old LLM `noryx_ml_bundle.zip`.
3. Listen to the inline Piper fine-tuned vs Kokoro v1.0 WAV players, then download `/content/noryx_voice_models.zip` (never overwrites `noryx_trained_models.zip`).
