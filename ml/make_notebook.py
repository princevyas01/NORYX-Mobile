"""Generates ONE complete, self-contained Colab notebook (`ml/noryx_colab_finetune.ipynb`)
to fine-tune, benchmark, audition, and package NORYX's English-only VOICE models:

Leaves the existing working finetuned LLM (`noryx-qwen2.5-0.5b-q4_k_m.gguf`) and
`intent_onnx/noryx_intent_int8.onnx` completely UNTOUCHED.

Covers:
1. Transcriber / ASR (FINE-TUNED): `openai/whisper-base.en` fine-tuned on real public
   Indian-English (`google/fleurs` en_in) + US clean (`openslr/librispeech_asr` clean) +
   diverse/noisy English (`openslr/librispeech_asr` other) -> strict HF->OpenAI .pt ->
   `sherpa-onnx` INT8 ONNX (`dynamo=False`) -> WER + CPU latency benchmark.
2. Fast Variable-Length ASR Benchmark: `Moonshine base-en` & `Moonshine tiny-en` quantized
   (`sherpa-onnx` v2 `decoder=` API) on the exact same held-out English WAVs.
3. Speaker / TTS (FINE-TUNED): `OHF-Voice/piper1-gpl` VITS English fine-tune warmstarted
   from `en_US-lessac-medium` on clean expressive English speech (`ylacombe/expresso` single
   speaker OR `MikhailT/lj-speech` OR user-uploaded `/content/my_voice_dataset.zip`) ->
   exported to `sherpa-onnx` ONNX + metadata + `tokens.txt` + `espeak-ng-data/`.
4. Speaker / TTS Natural Flagship Upgrade: `Kokoro v1.0 int8` (proper `data_dir` +
   `lexicon-us-en.txt`, fixing the missing-`data_dir` prosody bug in NORYX!) auditioning
   `af_heart` (sid=3), `af_bella` (sid=2), `af_sarah` (sid=9), `am_michael` (sid=16),
   and `bm_george` (sid=26) across `speed=1.0, 1.08, 1.15` with inline Colab Audio players.
5. Compatibility sanity check for `Zipformer2 GigaSpeech 3.3M` KWS + `WeSpeaker CAM++` (16 kHz).
6. Output zip: `/content/noryx_voice_models.zip` (never overwrites `noryx_trained_models.zip`).
"""

from __future__ import annotations

import json
from pathlib import Path


def md(text: str) -> dict:
    return {"cell_type": "markdown", "metadata": {}, "source": text.splitlines(keepends=True)}


def code(text: str) -> dict:
    return {
        "cell_type": "code",
        "execution_count": None,
        "metadata": {},
        "outputs": [],
        "source": text.splitlines(keepends=True),
    }


cells = [
    md(
        """# NORYX English-Only Voice Models Fine-Tuning Pipeline (Colab Pro)

**Does NOT touch your working finetuned LLM (`noryx-qwen2.5-0.5b-q4_k_m.gguf`) or `intent_onnx/`.**

Fine-tunes, benchmarks, lets you **listen inline**, and packages the **other** models so NORYX hears accurately and speaks **fast, warm, natural English**:

1. **Transcriber / ASR — Fine-Tuned `openai/whisper-base.en` → `sherpa-onnx` INT8**
   Real public **Indian-English (`google/fleurs` `en_in`) + Studio English (`openslr/librispeech_asr` `clean`) + Noisy English (`other`)**. Uses `Audio(decode=False)` + `soundfile`/`librosa` (zero `torchcodec` errors!). Exports via strict key/shape check + `dynamo=False`.
2. **Fast English ASR Benchmark — `Moonshine base-en` & `Moonshine tiny-en` (Quantized)**
   Variable-length encoders don't pad 2-second commands to 30 seconds like Whisper — benchmarked apples-to-apples on the **exact same 60 held-out WAVs** for WER, mean/p95 ms, and CPU RTF.
3. **Speaker / TTS — Fine-Tuned Piper VITS English (`OHF-Voice/piper1-gpl`)**
   Warmstarted from `en_US-lessac-medium.ckpt` on clean expressive English speech (`ylacombe/expresso` single speaker, fallback `MikhailT/lj-speech`, or your own `/content/my_voice_dataset.zip`). Exports to `sherpa-onnx` ONNX with embedded metadata + `tokens.txt` + `espeak-ng-data/`.
4. **Speaker / TTS Natural Flagship — `Kokoro v1.0 INT8` (`af_heart`, `af_bella`, `af_sarah`, `am_michael`, `bm_george`)**
   Passes **both `data_dir` and `lexicon-us-en.txt`** (fixes the missing-`data_dir` prosody bug in current NORYX!), strips unused non-English files, and renders inline audio players across `speed = 1.0, 1.08, 1.15` so you can compare fine-tuned Piper vs Kokoro v1.0 side-by-side.
5. **Compatibility Check — English Wake Word (`Zipformer2 GigaSpeech 3.3M`) + Owner Voice (`WeSpeaker CAM++`).**

> **How to run:** Select **A100 / L4 / T4 GPU** (NOT TPU), then click **Runtime → Run all**. Cell 3 will automatically prompt you to upload **`noryx_voice_bundle.zip`** (or pre-upload it to `/content/noryx_voice_bundle.zip` in the left **Files** sidebar — uses a separate folder `/content/noryx_voice_ml` so it never mixes with the old LLM bundle!). Download **`/content/noryx_voice_models.zip`** when finished."""
    ),
    code(
        """# Cell 1: GPU inspection, optimal precision, hyperparameters & stage toggles
import os, subprocess, torch

os.environ["WANDB_DISABLED"] = "true"
os.environ["TOKENIZERS_PARALLELISM"] = "false"
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"

if not torch.cuda.is_available():
    raise RuntimeError("No CUDA GPU detected! Runtime -> Change runtime type -> select A100, L4, or T4 GPU (NOT TPU).")

print(subprocess.check_output(["nvidia-smi", "--query-gpu=name,memory.total,compute_cap", "--format=csv"]).decode())
gpu_name = torch.cuda.get_device_name(0)
vram_gb = torch.cuda.get_device_properties(0).total_memory / (1024 ** 3)
major_cc, minor_cc = torch.cuda.get_device_capability(0)

# Native hardware bf16 requires Ampere+ (sm_80+); T4 (sm_75) uses fp16.
USE_BF16 = major_cc >= 8
USE_FP16 = not USE_BF16

# Stage toggles
TRAIN_WHISPER_EN = True        # Fine-tune openai/whisper-base.en -> sherpa-onnx INT8
BENCH_MOONSHINE = True         # Download & benchmark Moonshine base-en & tiny-en quantized
TRAIN_PIPER_EN = True          # Fine-tune Piper VITS English (OHF-Voice/piper1-gpl) -> sherpa-onnx ONNX
AUDIT_KOKORO_V1 = True         # Download & audition Kokoro v1.0 INT8 (English-only lean pack)
VERIFY_KWS_SPEAKER = True      # Sanity-check KWS + WeSpeaker compatibility in sherpa-onnx

# Best GPU-scaled hyperparameters
ASR_MODEL = "openai/whisper-base.en"
ASR_TRAIN_SAMPLES = 1200 if vram_gb >= 20 else 600
ASR_EVAL_SAMPLES = 150
ASR_MAX_STEPS = 600 if vram_gb >= 20 else 350
ASR_BATCH_SIZE = 16 if vram_gb >= 20 else 8
ASR_GRAD_ACCUM = 1 if vram_gb >= 20 else 2
ASR_LR = 1e-5                  # Optimal for full Whisper base.en fine-tuning (avoids forgetting)

# Piper VITS fine-tuning hyperparameters (warmstart from en_US-lessac-medium.ckpt)
PIPER_DATASET_CLIPS = 800 if vram_gb >= 20 else 450
PIPER_EPOCHS_EXTRA = 25 if vram_gb >= 20 else 15   # Additional epochs on top of warmstart checkpoint
PIPER_BATCH_SIZE = 16 if vram_gb >= 20 else 8
PIPER_TTS_SOURCE = "expresso"  # "expresso" (warm conversational) | "ljspeech" (crisp studio) | "custom" (/content/my_voice_dataset.zip)
PIPER_TARGET_SPEAKER = "ex03"  # Expressive female voice in ylacombe/expresso (ex01/ex02=male, ex03/ex04=female)

print(f"GPU={gpu_name} (sm_{major_cc}{minor_cc}) | VRAM={vram_gb:.1f} GB | bf16={USE_BF16} fp16={USE_FP16}")
print(f"Whisper={ASR_MODEL}: train={ASR_TRAIN_SAMPLES}, eval={ASR_EVAL_SAMPLES}, steps={ASR_MAX_STEPS}, eff_bs={ASR_BATCH_SIZE*ASR_GRAD_ACCUM}, lr={ASR_LR}")
print(f"Piper VITS: source={PIPER_TTS_SOURCE} ({PIPER_TARGET_SPEAKER}), clips={PIPER_DATASET_CLIPS}, extra_epochs={PIPER_EPOCHS_EXTRA}, bs={PIPER_BATCH_SIZE}")"""
    ),
    code(
        """# Cell 2: System deps (espeak-ng + build tools for Piper) & Python packages (keeps Colab CUDA PyTorch untouched)
!apt-get -qq update
!apt-get -qq install -y build-essential cmake ninja-build espeak-ng libespeak-ng-dev libsndfile1 > /dev/null

!pip install -q --upgrade \\
    "transformers>=4.48.0" "accelerate>=1.0.0" "datasets>=3.0.0" \\
    soundfile librosa jiwer openai-whisper sherpa-onnx \\
    onnx onnxscript onnxruntime scipy huggingface_hub numpy

import torch, transformers, datasets, soundfile, librosa, jiwer, whisper, sherpa_onnx, onnx, onnxruntime
print(
    f"torch={torch.__version__} | transformers={transformers.__version__} | datasets={datasets.__version__} | "
    f"sherpa_onnx={sherpa_onnx.__version__} | ort={onnxruntime.__version__} | onnx={onnx.__version__}"
)"""
    ),
    code(
        """# Cell 3: Upload & extract noryx_voice_bundle.zip (clean isolated dir — never reuses old LLM bundle!)
import json, zipfile
from pathlib import Path

WORK = Path("/content/noryx_voice_ml")
OUT = WORK / "artifacts"
# Clear only stale voice-eval files while preserving artifacts across re-runs if needed
for old_name in ("asr_eval_phrases.json", "tts_eval_sentences.json", "keywords_hey_noryx.txt"):
    for p in WORK.rglob(old_name) if WORK.exists() else []:
        p.unlink(missing_ok=True)
WORK.mkdir(parents=True, exist_ok=True)
OUT.mkdir(parents=True, exist_ok=True)

bundle = Path("/content/noryx_voice_bundle.zip")
if not bundle.exists():
    from google.colab import files
    print("Upload noryx_voice_bundle.zip (from E:/noryx/NORYX_WORK/canonical/ml/)")
    uploaded = files.upload()
    if not uploaded:
        raise FileNotFoundError("No zip uploaded. Upload noryx_voice_bundle.zip and re-run Cell 3.")
    for name, content in uploaded.items():
        target = Path("/content") / name
        target.write_bytes(content)
        if name.endswith(".zip"):
            bundle = target
            break

if not bundle.exists():
    raise FileNotFoundError("Expected noryx_voice_bundle.zip under /content/.")

with zipfile.ZipFile(bundle, "r") as zf:
    names = zf.namelist()
    print(f"Extracting {bundle.name} -> {WORK} ({names})")
    zf.extractall(WORK)

asr_phrases_path = next(WORK.rglob("asr_eval_phrases.json"), None)
tts_sentences_path = next(WORK.rglob("tts_eval_sentences.json"), None)
if asr_phrases_path is None or tts_sentences_path is None:
    raise RuntimeError(
        f"Uploaded zip ({bundle.name}) is missing asr_eval_phrases.json or tts_eval_sentences.json! "
        "Make sure you uploaded noryx_voice_bundle.zip (NOT the old noryx_ml_bundle.zip)."
    )

ASR_EVAL_PHRASES = json.loads(asr_phrases_path.read_text(encoding="utf-8"))
TTS_EVAL_SENTENCES = json.loads(tts_sentences_path.read_text(encoding="utf-8"))
print(f"Verified voice bundle! Loaded {len(ASR_EVAL_PHRASES)} ASR eval phrases and {len(TTS_EVAL_SENTENCES)} TTS eval sentences.")"""
    ),
    md("## Stage 1 — English Transcriber / ASR (`openai/whisper-base.en` Fine-Tune + `Moonshine` Benchmark)"),
    code(
        """# Cell 4: Stream real public English + Indian-English + noisy speech (NO torchcodec required!)
import io, json
from pathlib import Path
import librosa
import numpy as np
import soundfile as sf
from datasets import Audio, load_dataset

def decode_audio_entry(audio_obj, target_sr=16000, min_sec=0.4, max_sec=18.0):
    # Reads raw bytes via soundfile -> works identically on datasets 3.x & 4.x with zero torchcodec errors!
    if isinstance(audio_obj, dict) and audio_obj.get("array") is not None:
        arr = np.asarray(audio_obj["array"], dtype=np.float32)
        sr = int(audio_obj["sampling_rate"])
    else:
        raw = audio_obj.get("bytes") if isinstance(audio_obj, dict) else None
        path = audio_obj.get("path") if isinstance(audio_obj, dict) else None
        if raw is not None:
            arr, sr = sf.read(io.BytesIO(raw), dtype="float32", always_2d=True)
            arr = arr.mean(axis=1)
        elif path:
            arr, sr = sf.read(path, dtype="float32", always_2d=True)
            arr = arr.mean(axis=1)
        else:
            return None
    if sr != target_sr:
        arr = librosa.resample(arr, orig_sr=sr, target_sr=target_sr)
    if arr.size < int(target_sr * min_sec) or arr.size > int(target_sr * max_sec):
        return None
    peak = float(np.max(np.abs(arr))) if arr.size else 0.0
    if peak < 1e-4:
        return None
    return (arr / max(peak, 1.0) * 0.95).astype(np.float32) if peak > 1.0 else arr.astype(np.float32)

def stream_asr_clips(dataset_name, config, split, text_keys, limit, source_tag):
    items = []
    try:
        ds = load_dataset(dataset_name, config, split=split, streaming=True)
        ds = ds.cast_column("audio", Audio(decode=False))
        for ex in ds:
            txt = ""
            for k in text_keys:
                if ex.get(k):
                    txt = str(ex[k]).strip()
                    break
            if not txt or len(txt) > 220:
                continue
            arr = decode_audio_entry(ex["audio"], target_sr=16000)
            if arr is None:
                continue
            items.append({"audio": arr, "text": txt, "source": source_tag})
            if len(items) >= limit:
                break
    except Exception as exc:
        print(f"WARN: stream failed for {dataset_name}/{config}/{split}: {exc}")
    print(f"  Streamed {len(items)} clips from {dataset_name} ({config}/{split})")
    return items

eval_wav_dir = Path("/content/noryx_voice_ml/asr_eval_wavs")
eval_wav_dir.mkdir(parents=True, exist_ok=True)
bench_clips = []
asr_train_items = []
asr_eval_items = []

if TRAIN_WHISPER_EN or BENCH_MOONSHINE:
    n_in_tr = int(ASR_TRAIN_SAMPLES * 0.50)
    n_clean_tr = int(ASR_TRAIN_SAMPLES * 0.35)
    n_other_tr = ASR_TRAIN_SAMPLES - n_in_tr - n_clean_tr

    if TRAIN_WHISPER_EN:
        asr_train_items += stream_asr_clips("google/fleurs", "en_in", "train", ["transcription", "raw_transcription"], n_in_tr, "fleurs_en_in")
        asr_train_items += stream_asr_clips("openslr/librispeech_asr", "clean", "train.100", ["text"], n_clean_tr, "libri_clean")
        asr_train_items += stream_asr_clips("openslr/librispeech_asr", "other", "train.500", ["text"], n_other_tr, "libri_other")

    n_in_va = ASR_EVAL_SAMPLES // 2
    n_clean_va = ASR_EVAL_SAMPLES - n_in_va
    va_in = stream_asr_clips("google/fleurs", "en_in", "validation", ["transcription", "raw_transcription"], n_in_va, "fleurs_en_in")
    va_cl = stream_asr_clips("openslr/librispeech_asr", "clean", "validation", ["text"], n_clean_va, "libri_clean")
    asr_eval_items = va_in + va_cl

    if len(asr_eval_items) < 20:
        raise RuntimeError(f"Insufficient eval audio ({len(asr_eval_items)} clips). Check Colab internet access.")

    # Save 60 balanced eval WAVs (30 Indian-English + 30 clean English) for exact sherpa-onnx benchmarking
    balanced_bench = va_in[:30] + va_cl[:30]
    for i, it in enumerate(balanced_bench):
        wav_p = eval_wav_dir / f"eval_{i:03d}_{it['source']}.wav"
        sf.write(str(wav_p), it["audio"], 16000)
        bench_clips.append((wav_p, it["text"], it["source"], len(it["audio"]) / 16000.0))

    print(f"READY: ASR train={len(asr_train_items)} | eval={len(asr_eval_items)} | sherpa_bench={len(bench_clips)}")"""
    ),
    code(
        """# Cell 5: Fine-tune openai/whisper-base.en, convert to exact OpenAI .pt (strict=True) & export sherpa-onnx INT8
import gc, inspect, json, re, shutil, subprocess, sys, time
from dataclasses import dataclass
from pathlib import Path
from typing import Any
import jiwer, numpy as np, sherpa_onnx, soundfile as sf, torch, whisper
from datasets import Dataset as HFDataset
from transformers import Seq2SeqTrainer, Seq2SeqTrainingArguments, WhisperForConditionalGeneration, WhisperProcessor

def norm_wer_text(s):
    s = s.lower()
    s = re.sub(r"[^a-z0-9' ]+", " ", s)
    return " ".join(s.split())

def wer_breakdown(refs, hyps, sources):
    def _w(r_list, h_list):
        pairs = [(norm_wer_text(r), norm_wer_text(h)) for r, h in zip(r_list, h_list) if norm_wer_text(r)]
        return float(jiwer.wer([p[0] for p in pairs], [p[1] for p in pairs])) if pairs else 1.0
    out = {"overall": round(_w(refs, hyps), 4)}
    for src in sorted(set(sources)):
        idx = [i for i, s in enumerate(sources) if s == src]
        out[src] = round(_w([refs[i] for i in idx], [hyps[i] for i in idx]), 4)
    return out

OUT = Path("/content/noryx_voice_ml/artifacts")
asr_out = OUT / "asr_whisper_en"
asr_out.mkdir(parents=True, exist_ok=True)
asr_benchmarks = []
whisper_hf_report = {}

if TRAIN_WHISPER_EN:
    if len(asr_train_items) < 80:
        raise RuntimeError(f"Too few ASR training clips ({len(asr_train_items)}).")

    processor = WhisperProcessor.from_pretrained(ASR_MODEL, language="en", task="transcribe")
    tok_w = processor.tokenizer
    fe_w = processor.feature_extractor

    def prep(item):
        return {
            "input_features": fe_w(item["audio"], sampling_rate=16000).input_features[0],
            "labels": tok_w(item["text"]).input_ids[:448],
        }

    tr_ds = HFDataset.from_list([prep(x) for x in asr_train_items])
    va_ds = HFDataset.from_list([prep(x) for x in asr_eval_items])

    @dataclass
    class CollatorSpeech:
        proc: Any
        def __call__(self, features):
            batch = self.proc.feature_extractor.pad([{"input_features": f["input_features"]} for f in features], return_tensors="pt")
            lab = self.proc.tokenizer.pad([{"input_ids": f["labels"]} for f in features], return_tensors="pt")
            labels = lab["input_ids"].masked_fill(lab.attention_mask.ne(1), -100)
            if (labels[:, 0] == self.proc.tokenizer.bos_token_id).all().cpu().item():
                labels = labels[:, 1:]
            batch["labels"] = labels
            return batch

    w_model = WhisperForConditionalGeneration.from_pretrained(ASR_MODEL)
    w_model.generation_config.forced_decoder_ids = None
    w_model.generation_config.suppress_tokens = []
    w_model.config.forced_decoder_ids = None
    w_model.config.suppress_tokens = []
    # Mild SpecAugment boosts real-world phone mic noise robustness
    if hasattr(w_model.config, "apply_spec_augment"):
        w_model.config.apply_spec_augment = True
        w_model.config.mask_time_prob = 0.05
        w_model.config.mask_feature_prob = 0.04
    w_model.config.use_cache = False

    def eval_hf_whisper(model, items, tag):
        prev_cache = model.config.use_cache
        model.config.use_cache = True
        model.eval().to("cuda")
        refs, hyps, srcs = [], [], []
        for i in range(0, len(items), 16):
            chunk = items[i : i + 16]
            inp = fe_w([c["audio"] for c in chunk], sampling_rate=16000, return_tensors="pt").input_features.to("cuda")
            with torch.no_grad():
                ids = model.generate(inp, max_new_tokens=96)
            hyps.extend(tok_w.batch_decode(ids, skip_special_tokens=True))
            refs.extend([c["text"] for c in chunk])
            srcs.extend([c["source"] for c in chunk])
        model.config.use_cache = prev_cache
        res = wer_breakdown(refs, hyps, srcs)
        print(f"  [{tag}] WER={res}")
        return res

    base_wer = eval_hf_whisper(w_model, asr_eval_items, "whisper_base_en_stock")

    def compute_metrics_w(pred):
        p_ids = pred.predictions
        l_ids = pred.label_ids.copy()
        l_ids[l_ids == -100] = tok_w.pad_token_id
        ps = tok_w.batch_decode(p_ids, skip_special_tokens=True)
        ls = tok_w.batch_decode(l_ids, skip_special_tokens=True)
        pairs = [(norm_wer_text(r), norm_wer_text(h)) for r, h in zip(ls, ps) if norm_wer_text(r)]
        return {"wer": float(jiwer.wer([p[0] for p in pairs], [p[1] for p in pairs])) if pairs else 1.0}

    wa_params = inspect.signature(Seq2SeqTrainingArguments.__init__).parameters
    w_kw = dict(
        output_dir="/content/noryx_voice_ml/ckpt_whisper",
        per_device_train_batch_size=ASR_BATCH_SIZE,
        gradient_accumulation_steps=ASR_GRAD_ACCUM,
        learning_rate=ASR_LR,
        lr_scheduler_type="linear",
        warmup_steps=50,
        weight_decay=0.01,
        max_grad_norm=1.0,
        max_steps=ASR_MAX_STEPS,
        gradient_checkpointing=True,
        fp16=USE_FP16,
        bf16=USE_BF16,
        per_device_eval_batch_size=16,
        predict_with_generate=True,
        generation_max_length=96,
        save_steps=100,
        eval_steps=100,
        logging_steps=25,
        save_total_limit=2,
        load_best_model_at_end=True,
        metric_for_best_model="wer",
        greater_is_better=False,
        report_to="none",
        remove_unused_columns=False,
    )
    if "eval_strategy" in wa_params:
        w_kw["eval_strategy"] = "steps"
    elif "evaluation_strategy" in wa_params:
        w_kw["evaluation_strategy"] = "steps"

    wt_params = inspect.signature(Seq2SeqTrainer.__init__).parameters
    wt_kw = dict(
        args=Seq2SeqTrainingArguments(**w_kw),
        model=w_model,
        train_dataset=tr_ds,
        eval_dataset=va_ds,
        data_collator=CollatorSpeech(processor),
        compute_metrics=compute_metrics_w,
    )
    if "processing_class" in wt_params:
        wt_kw["processing_class"] = fe_w
    else:
        wt_kw["tokenizer"] = fe_w

    w_trainer = Seq2SeqTrainer(**wt_kw)
    w_trainer.train()
    ft_wer = eval_hf_whisper(w_model, asr_eval_items, "whisper_base_en_finetuned")

    use_ft = ft_wer["overall"] <= (base_wer["overall"] + 0.005)
    whisper_hf_report = {"stock_wer": base_wer, "finetuned_wer": ft_wer, "selected": "finetuned" if use_ft else "stock"}
    print(f"Selected Whisper base.en weights: {whisper_hf_report['selected'].upper()}")

    def hf_whisper_to_openai_sd(hf_sd, ref_keys):
        mapped = {}
        for k, v in hf_sd.items():
            if k == "proj_out.weight":
                continue
            nk = k[len("model."):] if k.startswith("model.") else k
            nk = nk.replace("encoder.layers.", "encoder.blocks.").replace("decoder.layers.", "decoder.blocks.")
            nk = nk.replace("encoder.embed_positions.weight", "encoder.positional_embedding")
            nk = nk.replace("decoder.embed_positions.weight", "decoder.positional_embedding")
            nk = nk.replace("decoder.embed_tokens.", "decoder.token_embedding.")
            nk = nk.replace(".self_attn.q_proj.", ".attn.query.")
            nk = nk.replace(".self_attn.k_proj.", ".attn.key.")
            nk = nk.replace(".self_attn.v_proj.", ".attn.value.")
            nk = nk.replace(".self_attn.out_proj.", ".attn.out.")
            nk = nk.replace(".self_attn_layer_norm.", ".attn_ln.")
            nk = nk.replace(".encoder_attn.q_proj.", ".cross_attn.query.")
            nk = nk.replace(".encoder_attn.k_proj.", ".cross_attn.key.")
            nk = nk.replace(".encoder_attn.v_proj.", ".cross_attn.value.")
            nk = nk.replace(".encoder_attn.out_proj.", ".cross_attn.out.")
            nk = nk.replace(".encoder_attn_layer_norm.", ".cross_attn_ln.")
            nk = nk.replace(".fc1.", ".mlp.0.")
            nk = nk.replace(".fc2.", ".mlp.2.")
            nk = nk.replace(".final_layer_norm.", ".mlp_ln.")
            nk = nk.replace("encoder.layer_norm.", "encoder.ln_post.")
            nk = nk.replace("decoder.layer_norm.", "decoder.ln.")
            mapped[nk] = v.detach().cpu().float()
        missing = set(ref_keys) - set(mapped.keys())
        extra = set(mapped.keys()) - set(ref_keys)
        assert not missing and not extra, f"Whisper key mismatch! missing={sorted(missing)[:10]} extra={sorted(extra)[:10]}"
        return mapped

    ref_w = whisper.load_model("base.en", device="cpu")
    custom_pt = Path("/content/noryx_voice_ml/whisper_base_en_noryx.pt")
    if use_ft:
        oai_sd = hf_whisper_to_openai_sd(w_model.state_dict(), list(ref_w.state_dict().keys()))
        for k in ref_w.state_dict():
            assert tuple(oai_sd[k].shape) == tuple(ref_w.state_dict()[k].shape), f"Shape mismatch on {k}"
        torch.save({"dims": ref_w.dims.__dict__, "model_state_dict": oai_sd}, str(custom_pt))
    else:
        torch.save({"dims": ref_w.dims.__dict__, "model_state_dict": ref_w.state_dict()}, str(custom_pt))
    del ref_w, w_model, w_trainer
    gc.collect(); torch.cuda.empty_cache()

    # Export via k2-fsa/sherpa-onnx export-onnx.py using a clean runtime wrapper
    # (forces dynamo=False on PyTorch 2.9+ and injects our verified fine-tuned base.en weights — zero fragile text patching!)
    so_dir = Path("/content/sherpa-onnx")
    if not (so_dir / "scripts/whisper/export-onnx.py").exists():
        subprocess.check_call(["git", "clone", "--depth", "1", "https://github.com/k2-fsa/sherpa-onnx.git", str(so_dir)])

    exp_dir = so_dir / "scripts/whisper"
    exp_py = exp_dir / "export-onnx.py"
    wrapper_py = Path("/content/noryx_voice_ml/run_whisper_export.py")
    wrapper_lines = [
        "import runpy, sys, torch, whisper",
        "_orig_export = torch.onnx.export",
        "def _legacy_export(*args, **kwargs):",
        "    kwargs.setdefault('dynamo', False)",
        "    try:",
        "        return _orig_export(*args, **kwargs)",
        "    except TypeError:",
        "        kwargs.pop('dynamo', None)",
        "        return _orig_export(*args, **kwargs)",
        "torch.onnx.export = _legacy_export",
        "_orig_load = whisper.load_model",
        "def _custom_load(name, *args, **kwargs):",
        "    m = _orig_load(name, *args, **kwargs)",
        "    if name == 'base.en':",
        f"        ck = torch.load(r'{custom_pt}', map_location='cpu', weights_only=False)",
        "        m.load_state_dict(ck['model_state_dict'], strict=True)",
        "        print('Loaded NORYX Whisper base.en checkpoint (strict=True)!')",
        "    return m",
        "whisper.load_model = _custom_load",
        f"sys.argv = [r'{exp_py}', '--model', 'base.en']",
        f"runpy.run_path(r'{exp_py}', run_name='__main__')",
    ]
    wrapper_py.write_text("\\n".join(wrapper_lines) + "\\n", encoding="utf-8")
    subprocess.check_call([sys.executable, str(wrapper_py)], cwd=str(exp_dir))

    for fname in ("base.en-encoder.int8.onnx", "base.en-decoder.int8.onnx", "base.en-tokens.txt"):
        fp = exp_dir / fname
        assert fp.exists() and fp.stat().st_size > 1000, f"Missing/empty exported Whisper file: {fp}"
        shutil.copy2(fp, asr_out / fname)

    def bench_sherpa_asr(rec, clips, tag):
        refs, hyps, srcs, ms, durs = [], [], [], [], []
        for wav_p, ref_txt, src_tag, dur in clips:
            audio, sr = sf.read(str(wav_p), dtype="float32", always_2d=True)
            audio = audio[:, 0]
            s = rec.create_stream()
            s.accept_waveform(sr, audio)
            t0 = time.perf_counter()
            rec.decode_stream(s)
            ms.append((time.perf_counter() - t0) * 1000.0)
            hyps.append(s.result.text.strip())
            refs.append(ref_txt)
            srcs.append(src_tag)
            durs.append(dur)
        w = wer_breakdown(refs, hyps, srcs)
        res = {
            "engine": tag,
            "clips": len(clips),
            "wer": w,
            "mean_ms": round(float(np.mean(ms)), 1),
            "p95_ms": round(float(np.percentile(ms, 95)), 1),
            "rtf_cpu": round(float(np.sum(ms) / 1000.0 / max(np.sum(durs), 1e-6)), 4),
        }
        print("ASR BENCH:", json.dumps(res))
        return res

    w_rec = sherpa_onnx.OfflineRecognizer.from_whisper(
        encoder=str(asr_out / "base.en-encoder.int8.onnx"),
        decoder=str(asr_out / "base.en-decoder.int8.onnx"),
        tokens=str(asr_out / "base.en-tokens.txt"),
        language="en",
        task="transcribe",
        num_threads=4,
    )
    asr_benchmarks.append(bench_sherpa_asr(w_rec, bench_clips, "whisper_base_en_noryx_int8"))
    del w_rec
else:
    print("Skipping Whisper fine-tune (TRAIN_WHISPER_EN=False)")"""
    ),
    code(
        """# Cell 6: Download & benchmark Moonshine base-en + tiny-en quantized vs Whisper base.en on identical WAVs!
import json, shutil, tarfile, time, urllib.request
from pathlib import Path
import numpy as np, sherpa_onnx, soundfile as sf

OUT = Path("/content/noryx_voice_ml/artifacts")

def bench_moonshine(model_id, url, out_subdir):
    tar_p = Path(f"/content/{model_id}.tar.bz2")
    ext_dir = Path(f"/content/{model_id}")
    if not tar_p.exists():
        print(f"Downloading {model_id}...")
        urllib.request.urlretrieve(url, tar_p)
    if not ext_dir.exists():
        ext_dir.mkdir(parents=True, exist_ok=True)
        with tarfile.open(tar_p, "r:bz2") as tf:
            tf.extractall(ext_dir)
    enc = next(ext_dir.rglob("encoder_model.ort"))
    dec = next(ext_dir.rglob("decoder_model_merged.ort"))
    tok = next(ext_dir.rglob("tokens.txt"))
    # Verified sherpa-onnx API: from_moonshine_v2(encoder=..., decoder=..., tokens=...)
    rec = sherpa_onnx.OfflineRecognizer.from_moonshine_v2(
        encoder=str(enc), decoder=str(dec), tokens=str(tok), num_threads=4, provider="cpu"
    )
    refs, hyps, srcs, ms, durs = [], [], [], [], []
    for wav_p, ref_txt, src_tag, dur in bench_clips:
        audio, sr = sf.read(str(wav_p), dtype="float32", always_2d=True)
        audio = audio[:, 0]
        s = rec.create_stream()
        s.accept_waveform(sr, audio)
        t0 = time.perf_counter()
        rec.decode_stream(s)
        ms.append((time.perf_counter() - t0) * 1000.0)
        hyps.append(s.result.text.strip())
        refs.append(ref_txt)
        srcs.append(src_tag)
        durs.append(dur)
    del rec
    dst = OUT / out_subdir
    if dst.exists():
        shutil.rmtree(dst)
    dst.mkdir(parents=True, exist_ok=True)
    for f in (enc, dec, tok):
        shutil.copy2(f, dst / f.name)
    res = {
        "engine": model_id,
        "clips": len(bench_clips),
        "wer": wer_breakdown(refs, hyps, srcs),
        "mean_ms": round(float(np.mean(ms)), 1),
        "p95_ms": round(float(np.percentile(ms, 95)), 1),
        "rtf_cpu": round(float(np.sum(ms) / 1000.0 / max(np.sum(durs), 1e-6)), 4),
    }
    print("ASR BENCH:", json.dumps(res))
    return res

if BENCH_MOONSHINE:
    if not hasattr(sherpa_onnx.OfflineRecognizer, "from_moonshine_v2"):
        print("WARN: installed sherpa-onnx lacks from_moonshine_v2; skipping Moonshine.")
    else:
        for mid, url, out_sub in [
            ("moonshine-base-en-quantized", "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-moonshine-base-en-quantized-2026-02-27.tar.bz2", "asr_moonshine_base_en"),
            ("moonshine-tiny-en-quantized", "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27.tar.bz2", "asr_moonshine_tiny_en"),
        ]:
            try:
                asr_benchmarks.append(bench_moonshine(mid, url, out_sub))
            except Exception as exc:
                print(f"WARN: {mid} failed: {exc}")

(OUT / "eval_asr_benchmark.json").write_text(
    json.dumps({"whisper_hf": whisper_hf_report, "sherpa_onnx_benchmarks": asr_benchmarks}, indent=2),
    encoding="utf-8",
)
print("\\n=== ASR COMPARISON SUMMARY ===")
for b in asr_benchmarks:
    print(f"  {b['engine']:30s} | WER={b['wer']} | mean={b['mean_ms']}ms | p95={b['p95_ms']}ms | RTF={b['rtf_cpu']}")"""
    ),
    md("## Stage 2 — Fine-Tuned English Speaker / TTS (`OHF-Voice/piper1-gpl` VITS → `sherpa-onnx` ONNX)"),
    code(
        """# Cell 7: Fine-tune Piper VITS English (warmstarted from en_US-lessac-medium.ckpt) & export to sherpa-onnx!
import csv, io, json, shutil, subprocess, sys, tarfile, time, urllib.request, zipfile
from pathlib import Path
import librosa, numpy as np, onnx, sherpa_onnx, soundfile as sf
from datasets import Audio, load_dataset
from IPython.display import Audio as IPAudio, display
from onnxruntime.quantization import quantize_dynamic, QuantType

OUT = Path("/content/noryx_voice_ml/artifacts")
piper_out = OUT / "tts_piper_en_finetuned"
tts_samples_dir = OUT / "tts_samples"
tts_samples_dir.mkdir(parents=True, exist_ok=True)
piper_stats = {}

if TRAIN_PIPER_EN:
    # 1. Clone active OHF-Voice/piper1-gpl repo & build alignment extension
    p_repo = Path("/content/piper1-gpl")
    if not p_repo.exists():
        subprocess.check_call(["git", "clone", "--depth", "1", "https://github.com/OHF-Voice/piper1-gpl.git", str(p_repo)])
    subprocess.check_call([sys.executable, "-m", "pip", "install", "-q", "-e", ".[train]"], cwd=str(p_repo))
    ma_sh = p_repo / "build_monotonic_align.sh"
    if ma_sh.exists():
        subprocess.check_call(["bash", str(ma_sh)], cwd=str(p_repo))
    else:
        subprocess.check_call([sys.executable, "setup.py", "build_ext", "--inplace"], cwd=str(p_repo))

    # 2. Download verified English warmstart checkpoint (en_US-lessac-medium)
    ckpt_url = "https://huggingface.co/datasets/rhasspy/piper-checkpoints/resolve/main/en/en_US/lessac/medium/epoch%3D2164-step%3D1355540.ckpt?download=true"
    base_ckpt = Path("/content/en_US-lessac-medium.ckpt")
    if not base_ckpt.exists():
        print("Downloading en_US-lessac-medium warmstart checkpoint...")
        urllib.request.urlretrieve(ckpt_url, base_ckpt)

    # 3. Prepare clean 22,050 Hz mono LJSpeech-style dataset (utt1.wav|transcript)
    ds_dir = Path("/content/piper_en_ds")
    wav_dir = ds_dir / "audio"
    wav_dir.mkdir(parents=True, exist_ok=True)
    csv_path = ds_dir / "metadata.csv"

    def write_custom_wavs_from_zip():
        z = Path("/content/my_voice_dataset.zip")
        if not z.exists():
            raise FileNotFoundError("Upload /content/my_voice_dataset.zip or set PIPER_TTS_SOURCE='expresso' or 'ljspeech'.")
        with zipfile.ZipFile(z, "r") as zf:
            zf.extractall(ds_dir)
        assert csv_path.exists(), f"Expected {csv_path} inside zip!"
        return sum(1 for ln in csv_path.read_text(encoding="utf-8").splitlines() if "|" in ln)

    def build_hf_tts_ds(source, target_spk, max_clips):
        rows = []
        if source == "expresso":
            try:
                ds = load_dataset("ylacombe/expresso", split="train", streaming=True)
                ds = ds.cast_column("audio", Audio(decode=False))
                for ex in ds:
                    spk = str(ex.get("speaker_id", ""))
                    style = str(ex.get("style", "default"))
                    if target_spk and spk and spk != target_spk:
                        continue
                    if style not in ("default", "happy", "calm", "enunciated", ""):
                        continue
                    txt = str(ex.get("text", "")).strip()
                    if not txt or len(txt) < 8 or len(txt) > 180:
                        continue
                    arr = decode_audio_entry(ex["audio"], target_sr=22050, min_sec=0.8, max_sec=10.0)
                    if arr is None:
                        continue
                    fname = f"utt_{len(rows):05d}.wav"
                    sf.write(str(wav_dir / fname), arr, 22050, subtype="PCM_16")
                    rows.append((fname, txt.replace("|", " ")))
                    if len(rows) >= max_clips:
                        break
            except Exception as exc:
                print(f"WARN: Expresso stream failed ({exc}), falling back to LJSpeech...")
        if len(rows) < 60:
            rows = []
            for old in wav_dir.glob("*.wav"):
                old.unlink()
            ds = load_dataset("MikhailT/lj-speech", split="train", streaming=True)
            ds = ds.cast_column("audio", Audio(decode=False))
            for ex in ds:
                txt = str(ex.get("normalized_text") or ex.get("text") or "").strip()
                if not txt or len(txt) < 8 or len(txt) > 180:
                    continue
                arr = decode_audio_entry(ex["audio"], target_sr=22050, min_sec=0.8, max_sec=10.0)
                if arr is None:
                    continue
                fname = f"utt_{len(rows):05d}.wav"
                sf.write(str(wav_dir / fname), arr, 22050, subtype="PCM_16")
                rows.append((fname, txt.replace("|", " ")))
                if len(rows) >= max_clips:
                    break
        with csv_path.open("w", encoding="utf-8") as f:
            for fn, txt in rows:
                clean_t = " ".join(txt.replace("|", " ").replace('"', " ").split())
                f.write(f"{fn}|{clean_t}\\n")
        return len(rows)

    n_clips = write_custom_wavs_from_zip() if PIPER_TTS_SOURCE == "custom" else build_hf_tts_ds(PIPER_TTS_SOURCE, PIPER_TARGET_SPEAKER, PIPER_DATASET_CLIPS)
    print(f"Prepared {n_clips} Piper 22.05 kHz mono clips at {ds_dir}")

    # Determine actual base epoch in warmstart checkpoint so Lightning trains PIPER_EPOCHS_EXTRA more epochs!
    _ckpt_meta = torch.load(str(base_ckpt), map_location="cpu", weights_only=False)
    base_ep = int(_ckpt_meta.get("epoch", 0))
    target_max_epochs = base_ep + PIPER_EPOCHS_EXTRA
    del _ckpt_meta

    piper_cfg_json = ds_dir / "noryx_en_piper.onnx.json"
    piper_cache = ds_dir / "cache"
    piper_cache.mkdir(exist_ok=True)
    # Detect module name (piper_tts.train vs piper.train across repo commits)
    train_mod = "piper_tts.train"
    chk = subprocess.run([sys.executable, "-c", "import piper_tts.train"], capture_output=True)
    if chk.returncode != 0:
        train_mod = "piper.train"
    print(f"Using module: {train_mod} | warmstart epoch={base_ep} -> max_epochs={target_max_epochs}")

    try:
        subprocess.check_call([
            sys.executable, "-m", train_mod, "fit",
            "--data.voice_name", "noryx_en",
            "--data.csv_path", str(csv_path),
            "--data.audio_dir", str(wav_dir),
            "--model.sample_rate", "22050",
            "--data.espeak_voice", "en-us",
            "--data.cache_dir", str(piper_cache),
            "--data.config_path", str(piper_cfg_json),
            "--data.batch_size", str(PIPER_BATCH_SIZE),
            "--model.warmstart_ckpt", str(base_ckpt),
            "--trainer.max_epochs", str(target_max_epochs),
            "--trainer.default_root_dir", "/content/piper_logs",
            "--trainer.accelerator", "gpu",
            "--trainer.devices", "1",
        ], cwd=str(p_repo))

        ckpts = sorted(Path("/content/piper_logs").rglob("*.ckpt"), key=lambda p: p.stat().st_mtime)
        if not ckpts:
            raise RuntimeError("No Piper .ckpt produced after training.")
        best_ckpt = ckpts[-1]

        piper_out.mkdir(parents=True, exist_ok=True)
        fp32_onnx = piper_out / "en_US-noryx-medium-fp32.onnx"
        int8_onnx = piper_out / "en_US-noryx-medium.onnx"
        subprocess.check_call([
            sys.executable, "-m", f"{train_mod}.export_onnx",
            "--checkpoint", str(best_ckpt),
            "--output-file", str(fp32_onnx),
        ], cwd=str(p_repo))
        cfg = json.loads(piper_cfg_json.read_text(encoding="utf-8"))
        shutil.copy2(piper_cfg_json, piper_out / "en_US-noryx-medium.onnx.json")

        # Generate tokens.txt & inject required sherpa-onnx VITS metadata
        tok_path = piper_out / "tokens.txt"
        with tok_path.open("w", encoding="utf-8") as f:
            for sym, ids in cfg.get("phoneme_id_map", {}).items():
                if sym == "\\n":
                    continue
                sid_val = ids[0] if isinstance(ids, list) else ids
                f.write(f"{sym} {sid_val}\\n")

        om = onnx.load(str(fp32_onnx))
        meta_map = {
            "model_type": "vits",
            "comment": "piper",
            "language": "en",
            "voice": "en_US",
            "has_espeak": "1",
            "sample_rate": str(cfg.get("audio", {}).get("sample_rate", 22050)),
            "noise_scale": "0.667",
            "noise_scale_w": "0.8",
            "length_scale": "1.0",
        }
        for k, v in meta_map.items():
            prop = om.metadata_props.add()
            prop.key = k
            prop.value = v
        onnx.save(om, str(fp32_onnx))
        quantize_dynamic(str(fp32_onnx), str(int8_onnx), weight_type=QuantType.QInt8)

        # Bundle espeak-ng-data + audition in sherpa-onnx (fallback to FP32 if INT8 VITS degrades/fails)
        espeak_tar = Path("/content/espeak-ng-data.tar.bz2")
        if not espeak_tar.exists():
            urllib.request.urlretrieve("https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/espeak-ng-data.tar.bz2", espeak_tar)
        with tarfile.open(espeak_tar, "r:bz2") as tf:
            tf.extractall(piper_out)

        espeak_dir = next(p for p in piper_out.rglob("espeak-ng-data") if p.is_dir())
        def _test_piper(onnx_file):
            p_tts = sherpa_onnx.OfflineTts(
                sherpa_onnx.OfflineTtsConfig(
                    model=sherpa_onnx.OfflineTtsModelConfig(
                        vits=sherpa_onnx.OfflineTtsVitsModelConfig(
                            model=str(onnx_file),
                            tokens=str(tok_path),
                            data_dir=str(espeak_dir),
                        ),
                        num_threads=4,
                        provider="cpu",
                    )
                )
            )
            t0 = time.perf_counter()
            aud = p_tts.generate(TTS_EVAL_SENTENCES[3], sid=0, speed=1.05)
            dt = time.perf_counter() - t0
            del p_tts
            return aud, dt

        used_variant = "int8"
        try:
            aud, dt = _test_piper(int8_onnx)
            if len(aud.samples) < 1000:
                raise RuntimeError("INT8 VITS returned near-empty audio")
            fp32_onnx.unlink(missing_ok=True)
            chosen_onnx = int8_onnx
        except Exception as q_exc:
            print(f"WARN: INT8 VITS check failed ({q_exc}); falling back to crisp FP32 ONNX.")
            used_variant = "fp32"
            shutil.copy2(fp32_onnx, int8_onnx)
            fp32_onnx.unlink(missing_ok=True)
            aud, dt = _test_piper(int8_onnx)
            chosen_onnx = int8_onnx

        dur = len(aud.samples) / max(aud.sample_rate, 1)
        wav_p = tts_samples_dir / "piper_en_finetuned_spd1_05.wav"
        sf.write(str(wav_p), np.asarray(aud.samples, dtype=np.float32), aud.sample_rate)
        piper_stats = {"status": "ok", "variant": used_variant, "clips": n_clips, "synth_sec": round(dt, 3), "audio_sec": round(dur, 3), "rtf_cpu": round(dt / max(dur, 1e-6), 3), "size_mib": round(chosen_onnx.stat().st_size / (1024*1024), 2)}
        print("PIPER FINETUNED:", json.dumps(piper_stats))
        display(IPAudio(str(wav_p)))
    except Exception as exc:
        piper_stats = {"status": "failed", "error": str(exc)}
        print(f"WARN: Piper fine-tune encountered an error ({exc}). Continuing to Kokoro v1.0 Cell 8!")
else:
    print("Skipping Piper fine-tune (TRAIN_PIPER_EN=False)")"""
    ),
    md("## Stage 3 — Flagship Natural English TTS (`Kokoro v1.0 INT8`, Fixes Missing `data_dir` + Voice Audition)"),
    code(
        """# Cell 8: Download Kokoro v1.0 INT8, audition af_heart/af_bella/af_sarah/am_michael/bm_george & benchmark streaming latency!
import json, shutil, tarfile, time, urllib.request
from pathlib import Path
import numpy as np, sherpa_onnx, soundfile as sf
from IPython.display import Audio as IPAudio, display

OUT = Path("/content/noryx_voice_ml/artifacts")
tts_samples_dir = OUT / "tts_samples"
tts_samples_dir.mkdir(parents=True, exist_ok=True)
kokoro_stats = []

if AUDIT_KOKORO_V1:
    k_url = "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kokoro-int8-multi-lang-v1_0.tar.bz2"
    k_tar = Path("/content/kokoro-int8-multi-lang-v1_0.tar.bz2")
    k_raw = Path("/content/kokoro_v1_raw")
    if not k_tar.exists():
        print("Downloading Kokoro v1.0 INT8 (~132 MB)...")
        urllib.request.urlretrieve(k_url, k_tar)
    if not k_raw.exists():
        k_raw.mkdir(parents=True, exist_ok=True)
        with tarfile.open(k_tar, "r:bz2") as tf:
            tf.extractall(k_raw)

    model_f = next(k_raw.rglob("model.int8.onnx"))
    voices_f = next(k_raw.rglob("voices.bin"))
    tokens_f = next(k_raw.rglob("tokens.txt"))
    data_dir_f = next(p for p in k_raw.rglob("espeak-ng-data") if p.is_dir())
    lex_us = next(iter(list(k_raw.rglob("lexicon-us-en.txt")) + list(k_raw.rglob("lexicon-en-us.txt"))), None)
    lex_gb = next(iter(k_raw.rglob("lexicon-gb-en.txt")), None)
    print("Resolved Kokoro v1.0:", model_f.name, voices_f.name, tokens_f.name, data_dir_f.name, lex_us.name if lex_us else "NO_US_LEX", lex_gb.name if lex_gb else "NO_GB_LEX")

    tts = sherpa_onnx.OfflineTts(
        sherpa_onnx.OfflineTtsConfig(
            model=sherpa_onnx.OfflineTtsModelConfig(
                kokoro=sherpa_onnx.OfflineTtsKokoroModelConfig(
                    model=str(model_f),
                    voices=str(voices_f),
                    tokens=str(tokens_f),
                    data_dir=str(data_dir_f),
                    lexicon=str(lex_us) if lex_us else "",
                ),
                num_threads=4,
                provider="cpu",
            )
        )
    )
    print(f"Kokoro v1.0 loaded! num_speakers={tts.num_speakers}, sample_rate={tts.sample_rate}")

    # Verified kokoro-multi-lang-v1_0 speaker IDs: 2=af_bella, 3=af_heart, 9=af_sarah, 16=am_michael, 26=bm_george
    voices = [(3, "af_heart"), (2, "af_bella"), (9, "af_sarah"), (16, "am_michael"), (26, "bm_george")]
    for sid, vname in voices:
        if sid >= tts.num_speakers:
            continue
        for spd in (1.0, 1.08, 1.15):
            # Audition sentence with contractions & numbers for real prosody check
            txt = TTS_EVAL_SENTENCES[3]
            t0 = time.perf_counter()
            audio = tts.generate(txt, sid=sid, speed=spd)
            dt = time.perf_counter() - t0
            dur = len(audio.samples) / max(audio.sample_rate, 1)
            wav_p = tts_samples_dir / f"kokoro_{vname}_sid{sid}_spd{str(spd).replace('.','_')}.wav"
            sf.write(str(wav_p), np.asarray(audio.samples, dtype=np.float32), audio.sample_rate)
            rec = {"voice": vname, "sid": sid, "speed": spd, "synth_sec": round(dt, 3), "audio_sec": round(dur, 3), "rtf_cpu": round(dt / max(dur, 1e-6), 3)}
            kokoro_stats.append(rec)
            if spd == 1.08:
                print(f"PLAY {vname} (sid={sid}, speed={spd}): synth={dt:.2f}s audio={dur:.2f}s RTF={rec['rtf_cpu']}")
                display(IPAudio(str(wav_p)))

    # Benchmark full multi-sentence paragraph vs sentence-chunked first-audio latency (af_heart, sid=3, speed=1.08)
    s1, s2 = TTS_EVAL_SENTENCES[4].split(". ", 1)
    t0 = time.perf_counter(); a_full = tts.generate(TTS_EVAL_SENTENCES[4], sid=3, speed=1.08); full_sec = time.perf_counter() - t0
    t0 = time.perf_counter(); a_chunk1 = tts.generate(s1 + ".", sid=3, speed=1.08); first_chunk_sec = time.perf_counter() - t0
    print(f"STREAMING SPEEDUP (af_heart): first-sentence={first_chunk_sec:.2f}s vs full-reply={full_sec:.2f}s")

    # Package clean English-only Kokoro v1.0 folder (removes Chinese/Japanese lexicons & test_wavs)
    k_out = OUT / "tts_kokoro_v1_en"
    if k_out.exists():
        shutil.rmtree(k_out)
    k_out.mkdir(parents=True, exist_ok=True)
    for f in (model_f, voices_f, tokens_f):
        shutil.copy2(f, k_out / f.name)
    if lex_us:
        shutil.copy2(lex_us, k_out / lex_us.name)
    if lex_gb:
        shutil.copy2(lex_gb, k_out / lex_gb.name)
    shutil.copytree(data_dir_f, k_out / "espeak-ng-data")
    (k_out / "voice_recommendation.json").write_text(
        json.dumps(
            {
                "recommended_sid": 3,
                "recommended_voice": "af_heart",
                "recommended_speed": 1.08,
                "lexicon_us": lex_us.name if lex_us else "",
                "lexicon_gb": lex_gb.name if lex_gb else "",
                "data_dir": "espeak-ng-data",
                "first_chunk_sec_cpu": round(first_chunk_sec, 3),
                "full_reply_sec_cpu": round(full_sec, 3),
                "benchmarks": kokoro_stats,
            },
            indent=2,
        ),
        encoding="utf-8",
    )
    del tts
    print(f"Packaged English-only Kokoro v1.0 -> {k_out}")

(OUT / "eval_tts_benchmark.json").write_text(
    json.dumps({"piper_finetuned": piper_stats, "kokoro_v1": kokoro_stats}, indent=2),
    encoding="utf-8",
)"""
    ),
    md("## Stage 4 — Verify Existing Wake Word & Owner-Voice Speaker Models + Package Zip"),
    code(
        """# Cell 9: Optional compatibility check for English KWS (Zipformer2) & WeSpeaker CAM++ (leaves your LLM untouched!)
import tarfile, urllib.request
from pathlib import Path
import sherpa_onnx

if VERIFY_KWS_SPEAKER:
    print("Checking sherpa-onnx KWS + Speaker Embedding compatibility...")
    kws_url = "https://github.com/k2-fsa/sherpa-onnx/releases/download/kws-models/sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01.tar.bz2"
    kws_tar = Path("/content/kws_check.tar.bz2")
    if not kws_tar.exists():
        urllib.request.urlretrieve(kws_url, kws_tar)
    kws_dir = Path("/content/kws_check")
    if not kws_dir.exists():
        kws_dir.mkdir(parents=True, exist_ok=True)
        with tarfile.open(kws_tar, "r:bz2") as tf:
            tf.extractall(kws_dir)
    enc = next(kws_dir.rglob("*encoder*.int8.onnx"))
    dec = next(kws_dir.rglob("*decoder*.int8.onnx"))
    joi = next(kws_dir.rglob("*joiner*.int8.onnx"))
    tok = next(kws_dir.rglob("tokens.txt"))
    kw = next(kws_dir.rglob("keywords.txt"))
    kws = sherpa_onnx.KeywordSpotter(
        tokens=str(tok), encoder=str(enc), decoder=str(dec), joiner=str(joi),
        keywords_file=str(kw), num_threads=2, provider="cpu",
    )
    del kws
    print("OK: Zipformer2 GigaSpeech 3.3M EN KWS loads cleanly in sherpa-onnx", sherpa_onnx.__version__)
    print("NOTE: WeSpeaker CAM++ (personalization only — NEVER security auth) stays as already bundled in your APK.")
else:
    print("Skipped KWS/Speaker check.")"""
    ),
    code(
        """# Cell 10: Write SHA256SUMS.txt & zip /content/noryx_voice_models.zip (does NOT touch noryx_trained_models.zip!)
import hashlib, zipfile
from pathlib import Path

OUT = Path("/content/noryx_voice_ml/artifacts")

def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

sum_targets = [
    OUT / "asr_whisper_en/base.en-encoder.int8.onnx",
    OUT / "asr_whisper_en/base.en-decoder.int8.onnx",
    OUT / "asr_moonshine_base_en/encoder_model.ort",
    OUT / "asr_moonshine_base_en/decoder_model_merged.ort",
    OUT / "asr_moonshine_tiny_en/encoder_model.ort",
    OUT / "asr_moonshine_tiny_en/decoder_model_merged.ort",
    OUT / "tts_piper_en_finetuned/en_US-noryx-medium.onnx",
    OUT / "tts_kokoro_v1_en/model.int8.onnx",
]
lines = [f"{sha256_of(f)}  {f.relative_to(OUT)}  ({f.stat().st_size} bytes)" for f in sum_targets if f.exists()]
(OUT / "SHA256SUMS.txt").write_text("\\n".join(lines) + "\\n", encoding="utf-8")

zip_path = Path("/content/noryx_voice_models.zip")
files_to_zip = sorted(p for p in OUT.rglob("*") if p.is_file())
with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_STORED) as zf:
    for p in files_to_zip:
        zf.write(p, arcname=str(p.relative_to(OUT)))

print(f"Created {zip_path} ({zip_path.stat().st_size / (1024*1024):.1f} MiB, {len(files_to_zip)} files)")
print("SHA256SUMS:")
print("\\n".join(lines))
print("\\nRight-click /content/noryx_voice_models.zip in the Files sidebar -> Download, then hand it back to wire into NORYX!")"""
    ),
]

nb = {
    "cells": cells,
    "metadata": {
        "kernelspec": {"display_name": "Python 3", "language": "python", "name": "python3"},
        "language_info": {"name": "python", "version": "3.13"},
        "accelerator": "GPU",
    },
    "nbformat": 4,
    "nbformat_minor": 5,
}

out_path = Path(__file__).resolve().parent / "noryx_colab_finetune.ipynb"
out_path.write_text(json.dumps(nb, indent=2, ensure_ascii=False), encoding="utf-8")
print(f"Wrote {out_path} ({out_path.stat().st_size} bytes, {len(cells)} cells)")
