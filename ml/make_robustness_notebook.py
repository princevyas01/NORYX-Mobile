"""Generates ONE dedicated Colab notebook (`ml/noryx_voice_robustness_colab.ipynb`)
focused on fixing weak WORD recognition (ASR), weak VOICE recognition (Owner Voice),
and WAKE WORD misses — especially with a COLD / BLOCKED NOSE / HOARSE VOICE / NOISY ROOM.

Leaves completely untouched:
- `noryx-qwen2.5-0.5b-q4_k_m.gguf` & `intent_onnx/` (`ml/trained_artifacts/`)
- `noryx_colab_finetune.ipynb` & `noryx_voice_bundle.zip`

Unique isolation:
- Input upload zip: `noryx_robustness_bundle.zip` (prompted automatically in Cell 3)
- Colab working dir: `/content/noryx_robust_ml`
- Output zip: `/content/noryx_robust_voice_models.zip`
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
        """# NORYX Cold / Blocked-Nose & Noisy-Speech Robustness Pipeline (Colab Pro)

Separate dedicated notebook to fix **weak word recognition (ASR)**, **weak owner-voice recognition**, and **missed wake words** — especially when you have a **cold, blocked nose, hoarse voice, or noisy room**.

**Leaves your working LLM (`noryx-qwen2.5-0.5b-q4_k_m.gguf`), `intent_onnx/`, and `noryx_colab_finetune.ipynb` completely untouched.**

### What This Notebook Builds (`/content/noryx_robust_voice_models.zip`)
1. **BIG Multi-Corpus English Dataset (~`10,000` clips on L4/A100, `4,000` on T4 — 10× larger):**
   Streams Parquet-native, non-gated public corpora with `Audio(decode=False)` + `soundfile`/`librosa` (zero `torchcodec` errors): `google/fleurs` (`en_in`), `openslr/librispeech_asr` (`clean` `train.360` + `other` `train.500`), `facebook/voxpopuli` (`en`), and `MLCommons/peoples_speech` (`clean`).
2. **Real DSP Cold / Blocked-Nose & Noisy-Room Augmentation (60% of training clips):**
   - Sinus congestion EQ (low-pass `2.4–3.5 kHz` + nasal notch `0.9–1.9 kHz` + low-mid boost `180–420 Hz`)
   - Hoarse/tired voice (pitch shift `-1.5..+1.0` semitones, breathy noise, volume drop, tempo drift)
   - Distant mic / noisy room (phone bandpass `250–3600 Hz`, pink noise `SNR 10–18 dB`, subtle slap echo)
3. **Stage A — Fine-Tuned `whisper-small.en` (L4/A100) / `base.en` (T4) → `sherpa-onnx` INT8:**
   4-bucket WER evaluation: **Clean**, **Indian-English**, **Cold / Blocked-Nose**, and **Noisy Distant Room**. Exports via strict HF→OpenAI `.pt` check + `dynamo=False` runtime wrapper and verifies inside `sherpa-onnx`.
4. **Stage B — 4-Backbone Cold-Tolerant Owner-Voice Speaker Benchmark (`EER` + `TAR@1%FAR` + Thresholds):**
   Tests `WeSpeaker CAM++`, `WeSpeaker ResNet34-LM`, `3D-Speaker ERes2Net`, and `3D-Speaker CAM++ Common Advanced` across real multi-speaker LibriSpeech clips (**clean vs cold-simulated same-speaker vs impostor**), plus **multi-condition healthy+cold centroid enrollment** gain, and packages the winning `.onnx`.
5. **Stage C — Cold/Nasal-Safe Wake Word (`Hey NORYX`) `keywords_hey_noryx_robust.txt`:**
   Adds nasal-stop shift variants (`N → D/B` when stuffed up) and validates **every token** against GigaSpeech 3.3M `tokens.txt`.

> **How to run:** Select **A100 / L4 / T4 GPU** (NOT TPU), click **Runtime → Run all**, and upload **`noryx_robustness_bundle.zip`** when Cell 3 prompts you."""
    ),
    code(
        """# Cell 1: GPU inspection, optimal precision, dataset scale & toggles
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

USE_BF16 = major_cc >= 8
USE_FP16 = not USE_BF16

# Toggles
TRAIN_ROBUST_ASR = True
BENCH_SPEAKER_COLD = True
BUILD_ROBUST_KWS = True
FORCE_SMALL_EN = False   # Set True on T4 if you want whisper-small.en (slower, stronger than base.en)

# Model & BIG dataset sizing (auto-scaled to GPU VRAM)
USE_SMALL = (vram_gb >= 20) or FORCE_SMALL_EN
ASR_MODEL = "openai/whisper-small.en" if USE_SMALL else "openai/whisper-base.en"
ASR_MODEL_TAG = "small.en" if USE_SMALL else "base.en"

TOTAL_TRAIN_CLIPS = 10000 if vram_gb >= 20 else 4000
TOTAL_EVAL_CLIPS = 200 if vram_gb >= 20 else 140
ASR_MAX_STEPS = 1200 if vram_gb >= 20 else 650
ASR_BATCH_SIZE = 16 if (vram_gb >= 35 or not USE_SMALL) else 8
ASR_GRAD_ACCUM = max(1, 32 // ASR_BATCH_SIZE)   # Effective batch = 32 (optimal for noisy big-data Whisper!)
ASR_LR = 1e-5 if USE_SMALL else 1.5e-5

print(f"GPU={gpu_name} (sm_{major_cc}{minor_cc}) | VRAM={vram_gb:.1f} GB | bf16={USE_BF16} fp16={USE_FP16}")
print(f"ASR={ASR_MODEL} ({ASR_MODEL_TAG}) | train={TOTAL_TRAIN_CLIPS} clips | eval={TOTAL_EVAL_CLIPS} clips | steps={ASR_MAX_STEPS} | eff_bs={ASR_BATCH_SIZE*ASR_GRAD_ACCUM} | lr={ASR_LR}")"""
    ),
    code(
        """# Cell 2: Install compatible audio & ML packages (keeps Colab CUDA PyTorch untouched)
!pip install -q --upgrade \\
    "transformers>=4.48.0" "accelerate>=1.0.0" "datasets>=3.0.0" \\
    soundfile librosa jiwer openai-whisper sherpa-onnx \\
    onnx onnxscript onnxruntime scipy scikit-learn huggingface_hub numpy

import torch, transformers, datasets, soundfile, librosa, scipy, jiwer, whisper, sherpa_onnx, onnxruntime
print(
    f"torch={torch.__version__} | transformers={transformers.__version__} | datasets={datasets.__version__} | "
    f"sherpa_onnx={sherpa_onnx.__version__} | ort={onnxruntime.__version__}"
)"""
    ),
    code(
        """# Cell 3: Upload & extract noryx_robustness_bundle.zip (isolated folder — zero collision!)
import json, zipfile
from pathlib import Path

WORK = Path("/content/noryx_robust_ml")
OUT = WORK / "artifacts"
for old_f in ("robustness_config.json", "keywords_hey_noryx_base.txt"):
    for p in WORK.rglob(old_f) if WORK.exists() else []:
        p.unlink(missing_ok=True)
WORK.mkdir(parents=True, exist_ok=True)
OUT.mkdir(parents=True, exist_ok=True)

bundle = Path("/content/noryx_robustness_bundle.zip")
if not bundle.exists():
    from google.colab import files
    print("Upload noryx_robustness_bundle.zip (from E:/noryx/NORYX_WORK/canonical/ml/)")
    uploaded = files.upload()
    if not uploaded:
        raise FileNotFoundError("No zip uploaded. Upload noryx_robustness_bundle.zip and re-run Cell 3.")
    for name, content in uploaded.items():
        target = Path("/content") / name
        target.write_bytes(content)
        if name.endswith(".zip"):
            bundle = target
            break

with zipfile.ZipFile(bundle, "r") as zf:
    names = zf.namelist()
    print(f"Extracting {bundle.name} -> {WORK} ({names})")
    zf.extractall(WORK)

cfg_path = next(WORK.rglob("robustness_config.json"), None)
if cfg_path is None:
    raise RuntimeError(
        f"Uploaded zip ({bundle.name}) is missing robustness_config.json! "
        "Make sure you uploaded noryx_robustness_bundle.zip (NOT noryx_ml_bundle.zip or noryx_voice_bundle.zip)."
    )
ROBUST_CFG = json.loads(cfg_path.read_text(encoding="utf-8"))
print("Verified robustness bundle:", ROBUST_CFG["bundle_id"], "| cold_profiles:", len(ROBUST_CFG["cold_eq_profiles"]))"""
    ),
    md("## DSP Cold / Blocked-Nose, Hoarse-Voice & Noisy-Room Acoustic Simulator"),
    code(
        """# Cell 4: Pure-SciPy cold / blocked-nose / hoarse / distant-room audio simulator (with inline audio preview!)
import numpy as np
from scipy.signal import butter, iirnotch, sosfiltfilt, lfilter
import librosa

def _norm_audio(x):
    x = np.asarray(x, dtype=np.float32)
    peak = float(np.max(np.abs(x))) if x.size else 0.0
    if peak < 1e-4:
        return x
    return (x / peak * 0.88).astype(np.float32) if peak > 0.95 else x

def _pink_noise(n, rng):
    # Fast Voss-style 1/f noise filter approximating indoor/fan/traffic noise
    white = rng.standard_normal(n).astype(np.float32)
    b = np.array([0.049922035, -0.095993537, 0.050612699, -0.004408786], dtype=np.float32)
    a = np.array([1.0, -2.494956002, 2.017265875, -0.522189400], dtype=np.float32)
    pink = lfilter(b, a, white).astype(np.float32)
    rms = float(np.sqrt(np.mean(pink ** 2))) + 1e-8
    return pink / rms

def _add_noise_snr(x, snr_db, rng):
    sig_rms = float(np.sqrt(np.mean(x ** 2))) + 1e-8
    noise = _pink_noise(len(x), rng)
    scale = sig_rms / (10.0 ** (snr_db / 20.0))
    return (x + noise * scale).astype(np.float32)

def simulate_cold_blocked_nose(x, sr=16000, rng=None, severity=None):
    \"\"\"Simulates nasal congestion / stuffed sinuses + hoarse muffled voice:
    - Low-pass muffling (2400-3500 Hz) reducing crisp consonants/sibilants
    - Nasal antiformant notch (900-1900 Hz) modeling blocked nasal cavity
    - Subtle low-mid chest/pharynx boom (180-420 Hz)
    - Optional hoarse pitch drop & breathy low-level noise + softer speaking volume
    \"\"\"
    rng = rng or np.random.default_rng()
    sev = float(severity if severity is not None else rng.uniform(0.35, 1.0))
    y = np.asarray(x, dtype=np.float32).copy()
    if y.size < 800:
        return y

    # 1. Low-pass sinus muffle
    lp_hz = float(np.clip(3800 - 1400 * sev + rng.uniform(-180, 180), 2100, 4200))
    sos_lp = butter(4, lp_hz / (sr * 0.5), btype="low", output="sos")
    y = sosfiltfilt(sos_lp, y).astype(np.float32)

    # 2. Nasal resonance notch (kills open nasal clarity)
    notch_hz = float(rng.uniform(950, 1850))
    q_val = float(rng.uniform(1.1, 2.2))
    b_n, a_n = iirnotch(notch_hz / (sr * 0.5), Q=q_val)
    notched = lfilter(b_n, a_n, y).astype(np.float32)
    y = ((1.0 - 0.7 * sev) * y + (0.7 * sev) * notched).astype(np.float32)

    # 3. Slight low-mid stuffy boost (180-420 Hz)
    sos_bp = butter(2, [180 / (sr * 0.5), 420 / (sr * 0.5)], btype="band", output="sos")
    y = (y + (0.28 * sev) * sosfiltfilt(sos_bp, y)).astype(np.float32)

    # 4. Mild pitch drop (hoarse/heavy vocal cords) on ~65% of calls
    if rng.random() < 0.65:
        n_steps = float(rng.uniform(-1.5, 0.8) * sev)
        if abs(n_steps) > 0.25:
            try:
                y = librosa.effects.pitch_shift(y, sr=sr, n_steps=n_steps)
            except Exception:
                pass

    # 5. Subtle breathiness noise & softer level
    if rng.random() < 0.7:
        y = _add_noise_snr(y, snr_db=float(rng.uniform(16.0, 28.0)), rng=rng)
    y = y * float(rng.uniform(0.35, 0.90))
    return _norm_audio(y)

def simulate_noisy_distant(x, sr=16000, rng=None):
    \"\"\"Simulates phone mic across a noisy room (bandpass + pink noise + subtle slap echo).\"\"\"
    rng = rng or np.random.default_rng()
    y = np.asarray(x, dtype=np.float32).copy()
    if y.size < 800:
        return y
    sos = butter(3, [250 / (sr * 0.5), 3600 / (sr * 0.5)], btype="band", output="sos")
    y = sosfiltfilt(sos, y).astype(np.float32)
    # Subtle room slap echo (18-45 ms)
    delay = int(sr * rng.uniform(0.018, 0.045))
    if delay < len(y):
        echo = np.zeros_like(y)
        echo[delay:] = y[:-delay] * float(rng.uniform(0.12, 0.28))
        y = y + echo
    y = _add_noise_snr(y, snr_db=float(rng.uniform(10.0, 18.0)), rng=rng)
    return _norm_audio(y)

def apply_training_aug(x, sr=16000, rng=None):
    \"\"\"60% augmented (25% cold, 20% noisy/distant, 15% cold+noisy), 40% clean.\"\"\"
    rng = rng or np.random.default_rng()
    p = rng.random()
    if p < 0.40:
        return _norm_audio(x)
    if p < 0.65:
        return simulate_cold_blocked_nose(x, sr, rng)
    if p < 0.85:
        return simulate_noisy_distant(x, sr, rng)
    return simulate_noisy_distant(simulate_cold_blocked_nose(x, sr, rng, severity=float(rng.uniform(0.4, 0.85))), sr, rng)

print("Cold/blocked-nose & noisy-room DSP simulator ready!")"""
    ),
    md("## Stream BIG Multi-Corpus English Dataset (Zero `torchcodec`, Zero Login)"),
    code(
        """# Cell 5: Stream up to 10,000 English clips (Indian-English + Studio + Noisy + Conversational)
import io
from pathlib import Path
import librosa, numpy as np, soundfile as sf
from datasets import Audio, load_dataset
from IPython.display import Audio as IPAudio, display

def decode_audio_bytes(audio_obj, target_sr=16000, min_sec=0.5, max_sec=18.0):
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
    if float(np.max(np.abs(arr))) < 1e-4:
        return None
    return _norm_audio(arr)

def stream_corpus(name, config, split, text_keys, limit, tag, speaker_key=None):
    items = []
    try:
        ds = load_dataset(name, config, split=split, streaming=True)
        ds = ds.cast_column("audio", Audio(decode=False))
        for ex in ds:
            txt = ""
            for k in text_keys:
                if ex.get(k):
                    txt = str(ex[k]).strip()
                    break
            if not txt or len(txt) < 4 or len(txt) > 220:
                continue
            arr = decode_audio_bytes(ex["audio"], target_sr=16000)
            if arr is None:
                continue
            spk = str(ex.get(speaker_key, "")) if speaker_key else ""
            items.append({"audio": arr, "text": txt, "source": tag, "speaker": spk})
            if len(items) >= limit:
                break
    except Exception as exc:
        print(f"WARN: failed streaming {name}/{config}/{split}: {exc}")
    print(f"  Streamed {len(items):5d} clips from {name} ({config}/{split})")
    return items

# Training allocation (~10,000 on L4/A100, ~4,000 on T4)
n_fleurs = int(TOTAL_TRAIN_CLIPS * 0.22)
n_lclean = int(TOTAL_TRAIN_CLIPS * 0.30)
n_lother = int(TOTAL_TRAIN_CLIPS * 0.26)
n_vox = int(TOTAL_TRAIN_CLIPS * 0.12)
n_ps = TOTAL_TRAIN_CLIPS - n_fleurs - n_lclean - n_lother - n_vox

asr_train_raw = []
if TRAIN_ROBUST_ASR:
    asr_train_raw += stream_corpus("google/fleurs", "en_in", "train", ["transcription", "raw_transcription"], n_fleurs, "fleurs_en_in")
    asr_train_raw += stream_corpus("openslr/librispeech_asr", "clean", "train.360", ["text"], n_lclean, "libri_clean", speaker_key="speaker_id")
    asr_train_raw += stream_corpus("openslr/librispeech_asr", "other", "train.500", ["text"], n_lother, "libri_other", speaker_key="speaker_id")
    asr_train_raw += stream_corpus("facebook/voxpopuli", "en", "train", ["normalized_text", "raw_text"], n_vox, "voxpopuli_en")
    asr_train_raw += stream_corpus("MLCommons/peoples_speech", "clean", "train", ["text"], n_ps, "peoples_speech")

# Held-out multi-speaker eval sets (used for BOTH 4-bucket ASR WER & 4-backbone Speaker cold-EER!)
ev_clean = stream_corpus("openslr/librispeech_asr", "clean", "test", ["text"], max(80, TOTAL_EVAL_CLIPS // 2), "libri_clean", speaker_key="speaker_id")
ev_in = stream_corpus("google/fleurs", "en_in", "test", ["transcription", "raw_transcription"], max(60, TOTAL_EVAL_CLIPS // 2), "fleurs_en_in")

if len(ev_clean) < 20:
    raise RuntimeError("Failed to load held-out evaluation speech. Check Colab internet access.")

# Build 4 held-out ASR eval buckets (deterministic seed)
aug_rng = np.random.default_rng(1234)
ev_cold = [{"audio": simulate_cold_blocked_nose(it["audio"], 16000, aug_rng, severity=0.80), "text": it["text"], "source": "cold_blocked_nose"} for it in (ev_clean[:30] + ev_in[:30])]
ev_noisy = [{"audio": simulate_noisy_distant(it["audio"], 16000, aug_rng), "text": it["text"], "source": "noisy_distant_room"} for it in (ev_clean[:30] + ev_in[:30])]
asr_eval_4bucket = ev_clean[:40] + ev_in[:40] + ev_cold + ev_noisy

# Preview one clean vs cold/blocked-nose pair inline so you can hear what we train against!
print(f"TOTAL TRAIN={len(asr_train_raw)} | 4-BUCKET EVAL={len(asr_eval_4bucket)} (clean={min(40,len(ev_clean))}, en_in={min(40,len(ev_in))}, cold={len(ev_cold)}, noisy={len(ev_noisy)})")
print("Preview 1 — Healthy/Clean clip:")
display(IPAudio(ev_clean[0]["audio"], rate=16000))
print("Preview 2 — Simulated Cold / Blocked-Nose version:")
display(IPAudio(ev_cold[0]["audio"], rate=16000))"""
    ),
    md("## Stage A — Cold-Robust English Transcriber Fine-Tune (`whisper-small.en` / `base.en` → `sherpa-onnx` INT8)"),
    code(
        """# Cell 6: Fine-tune Whisper with cold/blocked-nose + noisy augmentation, eval 4 buckets & export sherpa-onnx INT8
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

def wer_by_bucket(refs, hyps, sources):
    def _w(rl, hl):
        pairs = [(norm_wer_text(r), norm_wer_text(h)) for r, h in zip(rl, hl) if norm_wer_text(r)]
        return float(jiwer.wer([p[0] for p in pairs], [p[1] for p in pairs])) if pairs else 1.0
    out = {"overall": round(_w(refs, hyps), 4)}
    for src in sorted(set(sources)):
        idx = [i for i, s in enumerate(sources) if s == src]
        out[src] = round(_w([refs[i] for i in idx], [hyps[i] for i in idx]), 4)
    return out

OUT = Path("/content/noryx_robust_ml/artifacts")
asr_out = OUT / "asr_whisper_robust_en"
asr_out.mkdir(parents=True, exist_ok=True)
asr_report = {}

if TRAIN_ROBUST_ASR:
    if len(asr_train_raw) < 200:
        raise RuntimeError(f"Insufficient training clips ({len(asr_train_raw)}).")

    processor = WhisperProcessor.from_pretrained(ASR_MODEL, language="en", task="transcribe")
    tok_w = processor.tokenizer
    fe_w = processor.feature_extractor
    w_model = WhisperForConditionalGeneration.from_pretrained(ASR_MODEL)
    w_model.generation_config.forced_decoder_ids = None
    w_model.generation_config.suppress_tokens = []
    w_model.config.forced_decoder_ids = None
    w_model.config.suppress_tokens = []
    if hasattr(w_model.config, "apply_spec_augment"):
        w_model.config.apply_spec_augment = True
        w_model.config.mask_time_prob = 0.06
        w_model.config.mask_feature_prob = 0.05
    w_model.config.use_cache = False

    def eval_hf(model, items, tag):
        prev_cache = model.config.use_cache
        model.config.use_cache = True
        model.eval().to("cuda")
        refs, hyps, srcs = [], [], []
        for i in range(0, len(items), 16):
            ch = items[i : i + 16]
            inp = fe_w([c["audio"] for c in ch], sampling_rate=16000, return_tensors="pt").input_features.to("cuda")
            with torch.no_grad():
                ids = model.generate(inp, max_new_tokens=96)
            hyps.extend(tok_w.batch_decode(ids, skip_special_tokens=True))
            refs.extend([c["text"] for c in ch])
            srcs.extend([c["source"] for c in ch])
        model.config.use_cache = prev_cache
        res = wer_by_bucket(refs, hyps, srcs)
        print(f"  [{tag}] {json.dumps(res)}")
        return res

    base_wer = eval_hf(w_model, asr_eval_4bucket, f"{ASR_MODEL_TAG}_stock")

    # On-the-fly cold/blocked-nose + noisy augmentation inside a lightweight PyTorch Dataset (saves RAM!)
    class RobustWhisperDS(torch.utils.data.Dataset):
        def __init__(self, items, augment=True, seed=42):
            self.items = items
            self.augment = augment
            self.seed = seed
        def __len__(self):
            return len(self.items)
        def __getitem__(self, idx):
            it = self.items[idx]
            wav = it["audio"]
            if self.augment:
                rng = np.random.default_rng(self.seed + idx + int(time.time_ns() & 0xFFFF))
                wav = apply_training_aug(wav, 16000, rng)
            feats = fe_w(wav, sampling_rate=16000).input_features[0]
            labels = tok_w(it["text"]).input_ids[:448]
            return {"input_features": feats, "labels": labels}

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

    tr_ds = RobustWhisperDS(asr_train_raw, augment=True, seed=42)
    va_ds = RobustWhisperDS(asr_eval_4bucket, augment=False, seed=0)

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
        output_dir="/content/noryx_robust_ml/ckpt_whisper_robust",
        per_device_train_batch_size=ASR_BATCH_SIZE,
        gradient_accumulation_steps=ASR_GRAD_ACCUM,
        learning_rate=ASR_LR,
        lr_scheduler_type="cosine",
        warmup_steps=100,
        weight_decay=0.01,
        max_grad_norm=1.0,
        max_steps=ASR_MAX_STEPS,
        gradient_checkpointing=True,
        fp16=USE_FP16,
        bf16=USE_BF16,
        per_device_eval_batch_size=16,
        predict_with_generate=True,
        generation_max_length=96,
        save_steps=200,
        eval_steps=200,
        logging_steps=50,
        save_total_limit=2,
        load_best_model_at_end=True,
        metric_for_best_model="wer",
        greater_is_better=False,
        report_to="none",
        remove_unused_columns=False,
        dataloader_num_workers=2,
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
    ft_wer = eval_hf(w_model, asr_eval_4bucket, f"{ASR_MODEL_TAG}_robust_finetuned")

    use_ft = ft_wer["overall"] <= (base_wer["overall"] + 0.005)
    print(f"Whisper selection: {'FINE-TUNED' if use_ft else 'STOCK'} (stock={base_wer['overall']}, ft={ft_wer['overall']})")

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

    ref_w = whisper.load_model(ASR_MODEL_TAG, device="cpu")
    custom_pt = Path(f"/content/noryx_robust_ml/whisper_{ASR_MODEL_TAG}_robust.pt")
    if use_ft:
        oai_sd = hf_whisper_to_openai_sd(w_model.state_dict(), list(ref_w.state_dict().keys()))
        for k in ref_w.state_dict():
            assert tuple(oai_sd[k].shape) == tuple(ref_w.state_dict()[k].shape), f"Shape mismatch on {k}"
        torch.save({"dims": ref_w.dims.__dict__, "model_state_dict": oai_sd}, str(custom_pt))
    else:
        torch.save({"dims": ref_w.dims.__dict__, "model_state_dict": ref_w.state_dict()}, str(custom_pt))
    del ref_w, w_model, w_trainer
    gc.collect(); torch.cuda.empty_cache()

    so_dir = Path("/content/sherpa-onnx")
    if not (so_dir / "scripts/whisper/export-onnx.py").exists():
        subprocess.check_call(["git", "clone", "--depth", "1", "https://github.com/k2-fsa/sherpa-onnx.git", str(so_dir)])
    exp_dir = so_dir / "scripts/whisper"
    exp_py = exp_dir / "export-onnx.py"
    wrapper_py = Path("/content/noryx_robust_ml/run_whisper_export.py")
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
        f"    if name == '{ASR_MODEL_TAG}':",
        f"        ck = torch.load(r'{custom_pt}', map_location='cpu', weights_only=False)",
        "        m.load_state_dict(ck['model_state_dict'], strict=True)",
        f"        print('Loaded NORYX robust Whisper {ASR_MODEL_TAG} checkpoint (strict=True)!')",
        "    return m",
        "whisper.load_model = _custom_load",
        f"sys.argv = [r'{exp_py}', '--model', '{ASR_MODEL_TAG}']",
        f"runpy.run_path(r'{exp_py}', run_name='__main__')",
    ]
    wrapper_py.write_text("\\n".join(wrapper_lines) + "\\n", encoding="utf-8")
    subprocess.check_call([sys.executable, str(wrapper_py)], cwd=str(exp_dir))

    for suffix in ("encoder.int8.onnx", "decoder.int8.onnx", "tokens.txt"):
        fp = exp_dir / f"{ASR_MODEL_TAG}-{suffix}"
        assert fp.exists() and fp.stat().st_size > 1000, f"Missing {fp}"
        shutil.copy2(fp, asr_out / fp.name)

    # Verify exported INT8 ONNX inside sherpa-onnx across all 4 buckets!
    w_rec = sherpa_onnx.OfflineRecognizer.from_whisper(
        encoder=str(asr_out / f"{ASR_MODEL_TAG}-encoder.int8.onnx"),
        decoder=str(asr_out / f"{ASR_MODEL_TAG}-decoder.int8.onnx"),
        tokens=str(asr_out / f"{ASR_MODEL_TAG}-tokens.txt"),
        language="en", task="transcribe", num_threads=4,
    )
    refs, hyps, srcs, ms = [], [], [], []
    for it in asr_eval_4bucket:
        s = w_rec.create_stream()
        s.accept_waveform(16000, it["audio"])
        t0 = time.perf_counter()
        w_rec.decode_stream(s)
        ms.append((time.perf_counter() - t0) * 1000.0)
        hyps.append(s.result.text.strip())
        refs.append(it["text"])
        srcs.append(it["source"])
    del w_rec
    sh_wer = wer_by_bucket(refs, hyps, srcs)
    asr_report = {
        "model": ASR_MODEL,
        "train_clips": len(asr_train_raw),
        "stock_wer": base_wer,
        "finetuned_wer": ft_wer,
        "selected": "finetuned" if use_ft else "stock",
        "sherpa_onnx_int8_wer": sh_wer,
        "sherpa_mean_ms": round(float(np.mean(ms)), 1),
    }
    print("SHERPA-ONNX ROBUST ASR REPORT:", json.dumps(asr_report, indent=2))
    (OUT / "eval_robust_asr.json").write_text(json.dumps(asr_report, indent=2), encoding="utf-8")"""
    ),
    md("## Stage B — Cold-Tolerant Owner-Voice Speaker Recognition Benchmark (4 Backbones + Dual-Profile Gain)"),
    code(
        """# Cell 7: Benchmark 4 official VoxCeleb/English speaker backbones on CLEAN vs COLD/BLOCKED-NOSE vs IMPOSTOR!
import json, shutil, urllib.request
from collections import defaultdict
from pathlib import Path
import numpy as np, sherpa_onnx
from sklearn.metrics import roc_curve

OUT = Path("/content/noryx_robust_ml/artifacts")
spk_best_dir = OUT / "best_speaker_model"
spk_best_dir.mkdir(parents=True, exist_ok=True)
speaker_reports = []

def cos_sim(a, b):
    a = np.asarray(a, dtype=np.float32)
    b = np.asarray(b, dtype=np.float32)
    return float(np.dot(a, b) / ((np.linalg.norm(a) * np.linalg.norm(b)) + 1e-8))

def compute_eer_and_tar(same_scores, diff_scores):
    y_true = np.array([1] * len(same_scores) + [0] * len(diff_scores))
    y_score = np.array(list(same_scores) + list(diff_scores))
    fpr, tpr, thr = roc_curve(y_true, y_score)
    fnr = 1.0 - tpr
    i = int(np.argmin(np.abs(fpr - fnr)))
    eer = float((fpr[i] + fnr[i]) * 0.5)
    eer_thr = float(thr[i])
    # Threshold at <= 1% FAR (false accept rate)
    ok = np.where(fpr <= 0.01)[0]
    tar_1far = float(tpr[ok[-1]]) if len(ok) else 0.0
    thr_1far = float(thr[ok[-1]]) if len(ok) else float(eer_thr)
    return round(eer, 4), round(eer_thr, 4), round(tar_1far, 4), round(thr_1far, 4)

if BENCH_SPEAKER_COLD:
    # Group held-out LibriSpeech test clips by REAL speaker ID (>= 3 utterances per speaker)
    by_spk = defaultdict(list)
    for it in ev_clean:
        if it.get("speaker"):
            by_spk[it["speaker"]].append(it["audio"])
    usable_spks = [s for s, clips in by_spk.items() if len(clips) >= 3]
    print(f"Found {len(usable_spks)} multi-utterance held-out speakers for real same-vs-impostor cold testing.")
    if len(usable_spks) < 4:
        # Grab a few extra LibriSpeech test clips if needed
        extra_ev = stream_corpus("openslr/librispeech_asr", "clean", "test", ["text"], 260, "libri_clean_spk", speaker_key="speaker_id")
        by_spk = defaultdict(list)
        for it in extra_ev:
            if it.get("speaker"):
                by_spk[it["speaker"]].append(it["audio"])
        usable_spks = [s for s, clips in by_spk.items() if len(clips) >= 3]
        print(f"Expanded to {len(usable_spks)} real multi-utterance speakers.")

    candidates = [
        ("wespeaker_en_voxceleb_CAM++.onnx", "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/wespeaker_en_voxceleb_CAM%2B%2B.onnx"),
        ("wespeaker_en_voxceleb_resnet34_LM.onnx", "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/wespeaker_en_voxceleb_resnet34_LM.onnx"),
        ("3dspeaker_speech_eres2net_sv_en_voxceleb_16k.onnx", "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_eres2net_sv_en_voxceleb_16k.onnx"),
        ("3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx", "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx"),
    ]
    spk_rng = np.random.default_rng(77)
    spk_cache = Path("/content/speaker_models")
    spk_cache.mkdir(parents=True, exist_ok=True)

    # Pre-generate cold & noisy probe clips once so every backbone is scored identically
    probes = {}
    for spk in usable_spks[:25]:
        clips = by_spk[spk]
        probes[spk] = {
            "enroll_clean": clips[0],
            "enroll_cold_ref": simulate_cold_blocked_nose(clips[1], 16000, spk_rng, severity=0.65),
            "test_clean": clips[2],
            "test_cold": simulate_cold_blocked_nose(clips[2], 16000, spk_rng, severity=0.90),
            "test_noisy": simulate_noisy_distant(clips[2], 16000, spk_rng),
        }

    best_entry = None
    for fname, url in candidates:
        m_path = spk_cache / fname
        try:
            if not m_path.exists():
                print(f"Downloading {fname}...")
                urllib.request.urlretrieve(url, m_path)
            cfg = sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=str(m_path), num_threads=4, provider="cpu")
            if not cfg.validate():
                print(f"WARN: invalid config for {fname}")
                continue
            ext = sherpa_onnx.SpeakerEmbeddingExtractor(cfg)

            def emb(wav):
                st = ext.create_stream()
                st.accept_waveform(16000, np.asarray(wav, dtype=np.float32))
                st.input_finished()
                return np.asarray(ext.compute(st), dtype=np.float32)

            e_clean, e_dual, t_clean, t_cold, t_noisy = {}, {}, {}, {}, {}
            for spk, d in probes.items():
                ec = emb(d["enroll_clean"])
                ecold = emb(d["enroll_cold_ref"])
                e_clean[spk] = ec
                ed = (ec + ecold) * 0.5
                e_dual[spk] = ed / (np.linalg.norm(ed) + 1e-8)
                t_clean[spk] = emb(d["test_clean"])
                t_cold[spk] = emb(d["test_cold"])
                t_noisy[spk] = emb(d["test_noisy"])

            spks = list(probes.keys())
            same_cl = [cos_sim(e_clean[s], t_clean[s]) for s in spks]
            same_co = [cos_sim(e_clean[s], t_cold[s]) for s in spks]
            same_co_dual = [cos_sim(e_dual[s], t_cold[s]) for s in spks]
            same_no = [cos_sim(e_clean[s], t_noisy[s]) for s in spks]
            imp_cl = [cos_sim(e_clean[a], t_clean[b]) for a in spks for b in spks if a != b]
            imp_co = [cos_sim(e_clean[a], t_cold[b]) for a in spks for b in spks if a != b]
            imp_co_dual = [cos_sim(e_dual[a], t_cold[b]) for a in spks for b in spks if a != b]

            eer_clean, thr_clean, tar_clean, _ = compute_eer_and_tar(same_cl, imp_cl)
            eer_cold, thr_cold, tar_cold, thr1_cold = compute_eer_and_tar(same_co, imp_co)
            eer_dual, thr_dual, tar_dual, thr1_dual = compute_eer_and_tar(same_co_dual, imp_co_dual)

            rec = {
                "model": fname,
                "dim": int(ext.dim()),
                "size_mib": round(m_path.stat().st_size / (1024 * 1024), 2),
                "clean_same_mean": round(float(np.mean(same_cl)), 4),
                "cold_same_mean_healthy_enroll": round(float(np.mean(same_co)), 4),
                "cold_same_mean_dual_enroll": round(float(np.mean(same_co_dual)), 4),
                "noisy_same_mean": round(float(np.mean(same_no)), 4),
                "impostor_p99": round(float(np.percentile(imp_co, 99)), 4),
                "eer_clean": eer_clean,
                "eer_cold_healthy_enroll": eer_cold,
                "eer_cold_dual_enroll": eer_dual,
                "tar_at_1far_cold_healthy": tar_cold,
                "tar_at_1far_cold_dual": tar_dual,
                "recommended_thr_cold_1far": thr1_cold,
                "recommended_thr_dual_1far": thr1_dual,
            }
            speaker_reports.append(rec)
            print("SPK BENCH:", json.dumps(rec))
            if best_entry is None or (rec["eer_cold_dual_enroll"], -rec["tar_at_1far_cold_dual"]) < (best_entry[0]["eer_cold_dual_enroll"], -best_entry[0]["tar_at_1far_cold_dual"]):
                best_entry = (rec, m_path)
            del ext
        except Exception as exc:
            print(f"WARN: speaker model {fname} failed: {exc}")

    if best_entry:
        win_rec, win_path = best_entry
        for old in spk_best_dir.glob("*.onnx"):
            old.unlink()
        shutil.copy2(win_path, spk_best_dir / win_path.name)
        print(f"\\nWINNER (lowest cold-voice EER): {win_rec['model']} | cold_EER={win_rec['eer_cold_healthy_enroll']} -> dual_enroll_EER={win_rec['eer_cold_dual_enroll']} | rec_thr={win_rec['recommended_thr_dual_1far']}")
        print("TIP: Enroll 2-3 clips healthy + 1-2 clips quiet/nasal/tired inside NORYX (personalization only — never auth).")

(OUT / "eval_speaker_cold_benchmark.json").write_text(json.dumps(speaker_reports, indent=2), encoding="utf-8")"""
    ),
    md("## Stage C — Cold / Blocked-Nose Robust Wake Word (`Hey NORYX`) Keyword Pack"),
    code(
        """# Cell 8: Build & token-validate expanded cold/blocked-nose Hey NORYX keywords + package output zip!
import hashlib, json, tarfile, urllib.request, zipfile
from pathlib import Path

OUT = Path("/content/noryx_robust_ml/artifacts")
kws_out = OUT / "kws_robust"
kws_out.mkdir(parents=True, exist_ok=True)

if BUILD_ROBUST_KWS:
    kws_url = "https://github.com/k2-fsa/sherpa-onnx/releases/download/kws-models/sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01.tar.bz2"
    kws_tar = Path("/content/kws_giga.tar.bz2")
    kws_dir = Path("/content/kws_giga")
    if not kws_tar.exists():
        urllib.request.urlretrieve(kws_url, kws_tar)
    if not kws_dir.exists():
        kws_dir.mkdir(parents=True, exist_ok=True)
        with tarfile.open(kws_tar, "r:bz2") as tf:
            tf.extractall(kws_dir)
    tok_file = next(kws_dir.rglob("tokens.txt"))
    vocab = {ln.split()[0] for ln in tok_file.read_text(encoding="utf-8").splitlines() if ln.strip()}

    # Original 12 + cold/blocked-nose phonetic shifts (nasal /n/ -> denasalized /d/ or /b/, softened vowels)
    raw_variants = [
        # Standard Hey NORYX
        "▁HE Y ▁NO RI CK S @HEY_NORYX",
        "▁HE Y ▁NO R RI CK S @HEY_NORYX",
        "▁HE Y ▁NO RI X @HEY_NORYX",
        "▁HE Y ▁NO RA X @HEY_NORYX",
        "▁HE Y ▁NO R Y X @HEY_NORYX",
        "▁HE Y ▁NA RI CK S @HEY_NORYX",
        "▁HE Y ▁NO RI C S @HEY_NORYX",
        "▁HE Y ▁NA RI X @HEY_NORYX",
        "▁HE Y ▁NO RE CK S @HEY_NORYX",
        "▁HE Y ▁NO R E X @HEY_NORYX",
        "▁HE Y ▁NO RI K @HEY_NORYX",
        "▁HE Y ▁NO R I K @HEY_NORYX",
        # Cold / stuffed-nose denasalized shifts (N -> D/B, softer endings)
        "▁HE Y ▁DO RI CK S @HEY_NORYX",
        "▁HE Y ▁DO RI X @HEY_NORYX",
        "▁HE Y ▁DO RE CK S @HEY_NORYX",
        "▁HE Y ▁DO RI K @HEY_NORYX",
        "▁HE Y ▁BO RI CK S @HEY_NORYX",
        "▁HE Y ▁NO R IS @HEY_NORYX",
        "▁HE Y ▁NO RI CH @HEY_NORYX",
        "▁HE Y ▁N O R I X @HEY_NORYX",
        "▁HE Y ▁N OR I CK S @HEY_NORYX",
        "▁HE Y ▁NO R IG @HEY_NORYX",
        "▁H E Y ▁NO RI X @HEY_NORYX",
        "▁HE Y ▁NU RI CK S @HEY_NORYX",
        "▁HE Y ▁NO RI S @HEY_NORYX",
        "▁HE Y ▁DA RI X @HEY_NORYX",
        "▁A Y ▁NO RI X @HEY_NORYX",
        "▁HE Y ▁NO R R EX @HEY_NORYX",
    ]
    valid_lines, skipped = [], []
    seen = set()
    for line in raw_variants:
        if line in seen:
            continue
        seen.add(line)
        toks = [t for t in line.split() if not t.startswith("@")]
        missing = [t for t in toks if t not in vocab]
        if missing:
            skipped.append((line, missing))
        else:
            valid_lines.append(line)

    out_kw = kws_out / "keywords_hey_noryx_robust.txt"
    out_kw.write_text("\\n".join(valid_lines) + "\\n", encoding="utf-8")
    print(f"Validated {len(valid_lines)} cold-robust @HEY_NORYX lines (skipped {len(skipped)} missing-token candidates).")
    if skipped:
        print("  Skipped examples:", skipped[:5])

# Write SHA256SUMS.txt & package /content/noryx_robust_voice_models.zip
def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

targets = [
    *sorted((OUT / "asr_whisper_robust_en").glob("*.onnx")),
    *sorted((OUT / "best_speaker_model").glob("*.onnx")),
]
lines = [f"{sha256_of(f)}  {f.relative_to(OUT)}  ({f.stat().st_size} bytes)" for f in targets if f.exists()]
(OUT / "SHA256SUMS.txt").write_text("\\n".join(lines) + "\\n", encoding="utf-8")

zip_path = Path("/content/noryx_robust_voice_models.zip")
files = sorted(p for p in OUT.rglob("*") if p.is_file())
with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_STORED) as zf:
    for p in files:
        zf.write(p, arcname=str(p.relative_to(OUT)))
print(f"\\nCreated {zip_path} ({zip_path.stat().st_size / (1024*1024):.1f} MiB, {len(files)} files)")
print("\\n".join(lines))
print("\\nRight-click /content/noryx_robust_voice_models.zip in the Files sidebar -> Download!")"""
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

out_path = Path(__file__).resolve().parent / "noryx_voice_robustness_colab.ipynb"
out_path.write_text(json.dumps(nb, indent=2, ensure_ascii=False), encoding="utf-8")
print(f"Wrote {out_path} ({out_path.stat().st_size} bytes, {len(cells)} cells)")
