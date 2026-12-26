"""Generates ONE clean, self-contained Colab Pro notebook:
    E:/noryx/NORYX_WORK/canonical/ml/noryx_accent_voice_colab.ipynb

Fixes the exact failures from previous NORYX Colab runs:
1. T4 crash (`RuntimeError: gemm BFloat16` on sm_75):
   Strict precision guard — fp16 on compute capability < 8.0 (T4), bf16 on sm_80+ (L4/A100).
2. Clean/noisy ASR regression from aggressive synthetic augmentation:
   Loads REAL Indian English + neutral English + real background noise datasets with
   gentle room-style augmentation keeping >= 50% uncorrupted clean/real-accent clips,
   strict speaker-disjoint splits, optional personal voice clips upload in a fresh
   unique run folder, and an automatic promotion gate on real-accent & clean WER.
3. Slow Kokoro v1.0 INT8 TTS (rtf_cpu 3.63-6.20) & broken piper_tts.train (exit code 1):
   Benchmarks 4 ready-to-use official sherpa-onnx VITS Piper EN voices on CPU and
   selects the fastest high-clarity voice with rtf_cpu < 0.35.

Leaves completely untouched:
- ml/trained_artifacts/ (LLM GGUF, intent_onnx)
- noryx_voice_models.zip, noryx_robust_voice_models.zip
- existing .py / .ipynb files and all Dart/Kotlin files
"""

from __future__ import annotations

import json
from pathlib import Path


def md(text: str) -> dict:
    return {
        "cell_type": "markdown",
        "metadata": {},
        "source": text.strip("\n").splitlines(keepends=True),
    }


def code(text: str) -> dict:
    return {
        "cell_type": "code",
        "execution_count": None,
        "metadata": {},
        "outputs": [],
        "source": text.strip("\n").splitlines(keepends=True),
    }


TITLE_MD = r"""
# NORYX Accent-Robust ASR + Fast Offline EN TTS Pipeline (Colab Pro)

Self-contained 8-cell notebook built specifically to fix the three failures from earlier NORYX Colab runs:

| Previous Failure | How This Notebook Fixes It |
| --- | --- |
| T4 crash: `RuntimeError: gemm BFloat16` on compute capability `< 8.0` | Explicit precision guard: `fp16` on T4 (`sm_75`), `bf16` only on L4/A100 (`sm_80+`), plus CUDA check after `pip install`. |
| Whisper robust run (3,120 synthetic clips) regressed `libri_clean` (`4.48% -> 5.53%`, `6.13%` INT8) & `noisy_distant_room` (`7.58% -> 8.78%`, `9.78%` INT8) at `1,494 ms` vs Moonshine Base EN `441 ms` | Loads **real** Indian/accented English + neutral English + **real** background noise, keeps **`>= 50%` uncorrupted clean/real-accent clips**, uses strict **speaker-disjoint** splits, optional fresh upload of 30–60 personal phone clips, and enforces an **automatic promotion gate** (must improve real-accent WER AND keep clean WER regression `<= +0.5 pp`). |
| Kokoro v1.0 INT8 TTS ran at `rtf_cpu 3.63–6.20` (`11.2 s` for `3.1 s` audio) after `piper_tts.train` exited with status `1` | Drops `piper_tts.train` completely; benchmarks **Matcha-TTS + Vocos**, **Piper `-high`**, **KittenTTS**, **Piper `-medium`**, and **Kokoro v1.0 INT8 (`af_heart`)** side-by-side on CPU with inline audio players, ranking by naturalness tier first and fastest `rtf_cpu` as tie-breaker (`rtf_cpu < 0.45`). |

**Does NOT touch** `ml/trained_artifacts/`, `noryx-qwen2.5-0.5b-q4_k_m.gguf`, `noryx_voice_models.zip`, or `noryx_robust_voice_models.zip`.

> **Quick start:** Select **T4 / L4 / A100 GPU** (not TPU). To include your own 30–60 clips, set `UPLOAD_PERSONAL_CLIPS = True` in Cell 2. If you want gated Hugging Face corpora (`ai4bharat/IndicVoices`, `mozilla-foundation/common_voice_17_0`, `KoelLabs/L2Arctic`), store `HF_TOKEN` in Colab Secrets (the notebook automatically falls back to non-gated real accented English datasets without it). Output archive: **`/content/noryx_accent_fast_voice_models.zip`**.
"""


CELL_1_CODE = r"""
# Cell 1: Hardware detection, T4/L4/A100 precision guard, config & pinned installs
import importlib.metadata
import os
from pathlib import Path
import subprocess
import sys
import torch

os.environ["WANDB_DISABLED"] = "true"
os.environ["TOKENIZERS_PARALLELISM"] = "false"
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"

if not torch.cuda.is_available():
    raise RuntimeError(
        "No CUDA GPU detected! Go to Runtime -> Change runtime type -> select T4, L4, or A100 GPU."
    )

print(
    subprocess.check_output(
        ["nvidia-smi", "--query-gpu=name,memory.total,compute_cap", "--format=csv"]
    ).decode()
)

GPU_NAME = torch.cuda.get_device_name(0)
VRAM_GB = torch.cuda.get_device_properties(0).total_memory / (1024 ** 3)
MAJOR_CC, MINOR_CC = torch.cuda.get_device_capability(0)
CPU_CORES = os.cpu_count() or 2
BENCH_THREADS = max(1, min(4, CPU_CORES))

# Strict precision guard: T4 (sm_75) and older MUST use fp16, never bf16.
USE_BF16 = MAJOR_CC >= 8
USE_FP16 = not USE_BF16
TORCH_DTYPE = torch.bfloat16 if USE_BF16 else torch.float16

try:
    import psutil
    RAM_GB = psutil.virtual_memory().total / (1024 ** 3)
except Exception:
    RAM_GB = -1.0

print(
    f"GPU={GPU_NAME} (sm_{MAJOR_CC}{MINOR_CC}) | VRAM={VRAM_GB:.1f} GB | "
    f"CPU_CORES={CPU_CORES} (bench_threads={BENCH_THREADS}) | RAM={RAM_GB:.1f} GB"
)
print(f"PRECISION GUARD -> bf16={USE_BF16}, fp16={USE_FP16}, dtype={TORCH_DTYPE}")

# --- User-editable pipeline configuration ---
# Dataset scale knob:
#   "auto"     -> "large" (~20k clips) on L4/A100 (>=22 GB VRAM), "standard" (~5k clips) on T4 (<22 GB)
#   "standard" -> ~5,000 clips (~7-9 hrs), fast T4 baseline (~12-20 min)
#   "large"    -> ~20,000 clips (~28-35 hrs), balanced L4/A100 (~30-50 min)
#   "max"      -> ~50,000 clips (~70-85 hrs), A100/Pro+ High-RAM (~70-120 min)
DATASET_SCALE = "auto"
MOUNT_DRIVE = False                     # Set True on "large"/"max" to persist checkpoints to Google Drive

RESOLVED_SCALE = (
    ("large" if VRAM_GB >= 22 else "standard")
    if DATASET_SCALE == "auto"
    else DATASET_SCALE.lower().strip()
)
SCALE_PRESETS = {
    "standard": {
        "train_clips": 5000, "val_clips": 300,
        "test_clean": 120, "test_accent": 120, "test_noisy": 120,
        "noise_max": 150, "max_steps": 650,
        "edacc_scan_mult": 10, "user_repeat": 3,
        "use_extra_corpora": False,
    },
    "large": {
        "train_clips": 20000, "val_clips": 600,
        "test_clean": 200, "test_accent": 200, "test_noisy": 200,
        "noise_max": 300, "max_steps": 1600,
        "edacc_scan_mult": 25, "user_repeat": 4,
        "use_extra_corpora": True,
    },
    "max": {
        "train_clips": 50000, "val_clips": 1000,
        "test_clean": 250, "test_accent": 250, "test_noisy": 250,
        "noise_max": 500, "max_steps": 3000,
        "edacc_scan_mult": 40, "user_repeat": 5,
        "use_extra_corpora": True,
    },
}
if RESOLVED_SCALE not in SCALE_PRESETS:
    raise ValueError(f"DATASET_SCALE must be auto/standard/large/max (got {DATASET_SCALE!r})")
SCALE_CFG = SCALE_PRESETS[RESOLVED_SCALE]

WHISPER_ID = "openai/whisper-base.en"   # Switchable to "openai/whisper-small.en"
WHISPER_TAG = "small.en" if "small" in WHISPER_ID else "base.en"
USE_LORA = False                        # True = PEFT LoRA fine-tune (faster, lower drift); False = full fine-tune
ENABLE_GRAD_CHECKPOINTING = (
    (WHISPER_TAG == "small.en" and VRAM_GB < 20)
    or (RESOLVED_SCALE == "max" and VRAM_GB < 40)
)
MAX_TRAIN_CLIPS = SCALE_CFG["train_clips"]
MAX_VAL_CLIPS = SCALE_CFG["val_clips"]
TEST_CLEAN_CLIPS = SCALE_CFG["test_clean"]
TEST_ACCENT_CLIPS = SCALE_CFG["test_accent"]
TEST_NOISY_CLIPS = SCALE_CFG["test_noisy"]
NOISE_MAX_CLIPS = SCALE_CFG["noise_max"]
USER_CLIP_REPEAT = SCALE_CFG["user_repeat"]
CLEAN_KEEP_FRACTION = 0.58              # Hard minimum enforced later: >= 0.50 uncorrupted!
LABEL_SMOOTHING = 0.05
PROMOTION_MAX_CLEAN_REGRESSION = 0.005  # +0.5 percentage points max allowed clean WER drop
FORCE_KOKORO_TTS = False                # Set True to force packing Kokoro v1.0 INT8 (af_heart) even if rtf_cpu > 0.60
TTS_MAX_RTF_CPU = 0.45                  # Fast neural voice filter on Colab CPU

# Auto-guard system RAM for huge in-memory float32 arrays (~0.32 MB/clip at 16kHz 5s)
if RAM_GB > 0 and RAM_GB < 20 and MAX_TRAIN_CLIPS > 12000:
    print(f"RAM GUARD: detected {RAM_GB:.1f} GB RAM -> capping MAX_TRAIN_CLIPS {MAX_TRAIN_CLIPS} -> 12000 (enable High-RAM for 20k-50k).")
    MAX_TRAIN_CLIPS = 12000

DRIVE_CKPT_ROOT = None
if MOUNT_DRIVE:
    try:
        from google.colab import drive
        drive.mount("/content/drive")
        DRIVE_CKPT_ROOT = Path("/content/drive/MyDrive/noryx_accent_ckpts")
        DRIVE_CKPT_ROOT.mkdir(parents=True, exist_ok=True)
        print(f"Google Drive mounted for checkpoint persistence: {DRIVE_CKPT_ROOT}")
    except Exception as exc:
        print(f"WARN: MOUNT_DRIVE failed ({exc}); falling back to local /content checkpoints.")
        DRIVE_CKPT_ROOT = None

# Optional HF token (from env or Colab Secrets) for gated corpora like Svarah / IndicVoices / Common Voice / L2-ARCTIC
HF_TOKEN = os.environ.get("HF_TOKEN", "").strip()
if not HF_TOKEN:
    try:
        from google.colab import userdata
        HF_TOKEN = (userdata.get("HF_TOKEN") or "").strip()
    except Exception:
        HF_TOKEN = ""
print(f"HF_TOKEN detected: {'YES (gated datasets eligible)' if HF_TOKEN else 'NO (using public non-gated datasets + automatic fallbacks)'}")

# Install pinned, mutually compatible packages WITHOUT replacing Colab's CUDA torch.
# Note: no torch/torchaudio/torchvision listed here so Colab CUDA builds stay intact.
!pip install -q --upgrade "sherpa-onnx>=1.12.0"
!pip install -q \
    "datasets>=3.0.0,<5.0.0" \
    "transformers>=4.48.0,<5.0.0" \
    "peft>=0.13.0,<1.0.0" \
    "accelerate>=1.0.0,<2.0.0" \
    "jiwer>=3.0.0,<5.0.0" \
    "soundfile>=0.12.1" \
    "librosa>=0.10.2" \
    "onnxruntime>=1.18.0" \
    "huggingface_hub>=0.26.0" \
    "onnx>=1.16.0" \
    "onnxscript>=0.1.0" \
    "openai-whisper>=20231117" \
    "scipy>=1.11.0"

import accelerate, datasets, huggingface_hub, jiwer, librosa, numpy, onnx, onnxruntime, peft, scipy, sherpa_onnx, soundfile, transformers

def _pkg_ver(dist_name: str, mod=None) -> str:
    if mod is not None:
        v = getattr(mod, "__version__", None)
        if v:
            return str(v)
    try:
        return importlib.metadata.version(dist_name)
    except Exception:
        return "unknown"

assert torch.cuda.is_available(), "CUDA torch broke during pip install! Restart runtime and re-run Cell 1."
print(
    f"Installed OK | torch={_pkg_ver('torch', torch)} (cuda={torch.version.cuda}) | "
    f"transformers={_pkg_ver('transformers', transformers)} | datasets={_pkg_ver('datasets', datasets)} | "
    f"peft={_pkg_ver('peft', peft)} | accelerate={_pkg_ver('accelerate', accelerate)} | "
    f"jiwer={_pkg_ver('jiwer', jiwer)} | sherpa_onnx={_pkg_ver('sherpa-onnx', sherpa_onnx)} | "
    f"ort={_pkg_ver('onnxruntime', onnxruntime)} | hf_hub={_pkg_ver('huggingface-hub', huggingface_hub)}"
)
print(
    f"Config -> DATASET_SCALE={DATASET_SCALE} (resolved={RESOLVED_SCALE}) | "
    f"WHISPER_ID={WHISPER_ID} | USE_LORA={USE_LORA} | grad_ckpt={ENABLE_GRAD_CHECKPOINTING} | "
    f"train_cap={MAX_TRAIN_CLIPS} | val_cap={MAX_VAL_CLIPS} | noise_cap={NOISE_MAX_CLIPS} | "
    f"user_repeat={USER_CLIP_REPEAT}x | clean_keep={CLEAN_KEEP_FRACTION:.2f} | mount_drive={MOUNT_DRIVE}"
)
"""


CELL_2_CODE = r"""
# Cell 2: Unique fresh run folder + optional upload of personal phone voice clips zip
# Expected zip layout (e.g. my_noryx_voice_clips_20261226.zip):
#   audio/*.wav
#   metadata.csv  (columns: file,text,split   where split in {train, val, holdout})
import csv
import io
import uuid
import zipfile
from datetime import datetime, timezone
from pathlib import Path
import librosa
import numpy as np
import soundfile as sf

# Set True if you want to upload your own 30-60 short phone clips right now.
# Leave False to skip cleanly and run strictly on public datasets first.
UPLOAD_PERSONAL_CLIPS = False

RUN_TAG = datetime.now(timezone.utc).strftime("%Y%m%d_%H%M%S") + "_" + uuid.uuid4().hex[:6]
WORK = Path(f"/content/noryx_accent_run_{RUN_TAG}")
USER_CLIP_DIR = WORK / "user_clips"
EVAL_WAV_DIR = WORK / "eval_wavs"
OUT = WORK / "artifacts"
for d in (WORK, USER_CLIP_DIR, EVAL_WAV_DIR, OUT):
    d.mkdir(parents=True, exist_ok=True)

print(f"Fresh isolated run directory: {WORK}")
print("No prior /content/ uploads or caches will be silently reused for personal clips.")

user_clips = {"train": [], "val": [], "user_holdout": []}
user_upload_info = {"uploaded": False, "zip_name": None, "counts": {"train": 0, "val": 0, "user_holdout": 0}}

def _norm_audio(x: np.ndarray) -> np.ndarray:
    x = np.asarray(x, dtype=np.float32)
    peak = float(np.max(np.abs(x))) if x.size else 0.0
    if peak < 1e-4:
        return x
    if peak > 0.95:
        x = x / peak * 0.88
    return x.astype(np.float32)

def _load_wav_16k(path: Path, target_sr: int = 16000, min_sec: float = 0.3, max_sec: float = 25.0):
    arr, sr = sf.read(str(path), dtype="float32", always_2d=True)
    arr = arr.mean(axis=1)
    if sr != target_sr:
        arr = librosa.resample(arr, orig_sr=sr, target_sr=target_sr)
    if arr.size < int(target_sr * min_sec) or arr.size > int(target_sr * max_sec):
        return None
    if float(np.max(np.abs(arr))) < 1e-4:
        return None
    return _norm_audio(arr)

def _safe_extract_zip(zip_path: Path, dest: Path) -> None:
    dest_resolved = dest.resolve()
    with zipfile.ZipFile(zip_path, "r") as zf:
        for member in zf.infolist():
            target = (dest / member.filename).resolve()
            if not str(target).startswith(str(dest_resolved) + "/") and target != dest_resolved:
                raise RuntimeError(f"Unsafe path in zip archive: {member.filename}")
        zf.extractall(dest)

if UPLOAD_PERSONAL_CLIPS:
    try:
        from google.colab import files
        print("Upload your uniquely named zip (e.g. my_noryx_voice_clips_<tag>.zip) containing audio/*.wav and metadata.csv ...")
        uploaded = files.upload()
    except Exception as exc:
        print(f"WARN: google.colab.files.upload() unavailable or skipped ({exc}). Continuing with public datasets only.")
        uploaded = {}

    if not uploaded:
        print("No zip uploaded — skipping personal clips cleanly with zero error.")
    else:
        zip_name, zip_bytes = None, None
        for nm, content in uploaded.items():
            if nm.lower().endswith(".zip"):
                zip_name, zip_bytes = Path(nm).name, content
                break
        if zip_name is None:
            print("WARN: Uploaded item was not a .zip file; skipping personal clips cleanly.")
        else:
            if not zip_name.startswith("my_noryx_voice_clips"):
                print(f"NOTE: Prefer unique prefix my_noryx_voice_clips_<tag>.zip (received {zip_name}). Proceeding safely into fresh folder.")
            local_zip = USER_CLIP_DIR / zip_name
            local_zip.write_bytes(zip_bytes)
            extract_dir = USER_CLIP_DIR / "extracted"
            extract_dir.mkdir(parents=True, exist_ok=True)
            _safe_extract_zip(local_zip, extract_dir)

            meta_path = next(
                (p for p in extract_dir.rglob("metadata.csv") if "__MACOSX" not in p.parts),
                None,
            )
            if meta_path is None:
                raise RuntimeError(f"Uploaded zip '{zip_name}' is missing metadata.csv (required columns: file,text,split).")

            base_dir = meta_path.parent
            skipped = 0
            with meta_path.open("r", encoding="utf-8-sig", newline="") as f:
                reader = csv.DictReader(f)
                cols = {c.strip().lower(): c for c in (reader.fieldnames or [])}
                for req in ("file", "text", "split"):
                    if req not in cols:
                        raise RuntimeError(f"metadata.csv missing required column '{req}'. Found: {reader.fieldnames}")
                for row in reader:
                    rel_file = (row[cols["file"]] or "").strip().replace("\\", "/")
                    txt = (row[cols["text"]] or "").strip()
                    sp_raw = (row[cols["split"]] or "").strip().lower()
                    if not rel_file or not txt:
                        skipped += 1
                        continue
                    wav_p = base_dir / rel_file
                    if not wav_p.exists():
                        alt_p = base_dir / "audio" / Path(rel_file).name
                        wav_p = alt_p if alt_p.exists() else wav_p
                    if not wav_p.exists():
                        print(f"  WARN: missing wav referenced in metadata.csv: {rel_file}")
                        skipped += 1
                        continue
                    wav = _load_wav_16k(wav_p)
                    if wav is None:
                        print(f"  WARN: skipped invalid/silent/out-of-range wav: {rel_file}")
                        skipped += 1
                        continue
                    if sp_raw in ("train", "tr"):
                        bucket = "train"
                    elif sp_raw in ("val", "valid", "validation", "dev"):
                        bucket = "val"
                    elif sp_raw in ("holdout", "test", "eval", "user_holdout"):
                        bucket = "user_holdout"
                    else:
                        print(f"  WARN: unknown split '{sp_raw}' for {rel_file}; skipping.")
                        skipped += 1
                        continue
                    user_clips[bucket].append({
                        "audio": wav,
                        "text": txt,
                        "source": f"user_{bucket}",
                        "speaker": "user_owner:0",
                        "is_accent": True,
                        "duration": float(wav.size / 16000.0),
                    })
            # Remove Colab's raw copy in /content if one was written there
            stale_copy = Path("/content") / zip_name
            if stale_copy.exists() and stale_copy != local_zip:
                stale_copy.unlink(missing_ok=True)
            user_upload_info = {
                "uploaded": True,
                "zip_name": zip_name,
                "counts": {k: len(v) for k, v in user_clips.items()},
                "skipped": skipped,
            }
            print("Loaded personal clips:", user_upload_info)
else:
    print("UPLOAD_PERSONAL_CLIPS=False — skipping personal clip upload cleanly (public datasets only).")
"""


CELL_3_CODE = r"""
# Cell 3: Load REAL Indian English + neutral English + real noise datasets
# Graceful fallbacks (no single-dataset abort), gentle room augmentation keeping >= 50% uncorrupted,
# and STRICT speaker-disjoint train / val / test_clean / test_accent_real / test_noisy splits.
import io
import json
import random
from collections import defaultdict
from pathlib import Path
import librosa
import numpy as np
import soundfile as sf
from datasets import Audio, load_dataset
from scipy.signal import butter, iirnotch, lfilter, sosfiltfilt

SEED = 42
rng_py = random.Random(SEED)
rng_np = np.random.default_rng(SEED)

# --- Audio decoding & gentle room-style DSP (NO harsh cold muffle that broke clean WER!) ---
def decode_audio_safe(audio_obj, target_sr=16000, min_sec=0.5, max_sec=16.0):
    if audio_obj is None:
        return None
    if isinstance(audio_obj, dict) and audio_obj.get("array") is not None:
        arr = np.asarray(audio_obj["array"], dtype=np.float32)
        sr = int(audio_obj.get("sampling_rate") or target_sr)
        if arr.ndim > 1:
            arr = arr.mean(axis=1)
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

def _pink_noise_fallback(n, rng):
    white = rng.standard_normal(n).astype(np.float32)
    b = np.array([0.049922035, -0.095993537, 0.050612699, -0.004408786], dtype=np.float32)
    a = np.array([1.0, -2.494956002, 2.017265875, -0.522189400], dtype=np.float32)
    pink = lfilter(b, a, white).astype(np.float32)
    rms = float(np.sqrt(np.mean(pink ** 2))) + 1e-8
    return pink / rms

def load_real_noise_bank(max_clips=150, target_sr=16000):
    bank = []
    sources = [
        ("voice-biomarkers/DEMAND-acoustic-noise", None, "train", "DEMAND"),
        ("FluidInference/musan", "noise", "train", "MUSAN_noise"),
        ("ashraq/esc50", None, "train", "ESC50"),
    ]
    per_src_cap = max(50, int(np.ceil(max_clips / len(sources))))
    for repo, cfg, sp, tag in sources:
        if len(bank) >= max_clips:
            break
        loaded = 0
        try:
            kwargs = {"split": sp, "streaming": True}
            if cfg is not None:
                ds = load_dataset(repo, cfg, **kwargs)
            else:
                ds = load_dataset(repo, **kwargs)
            cols_known = ds.column_names
            audio_col = "audio" if (cols_known is None or "audio" in cols_known) else None
            if audio_col:
                try:
                    ds = ds.cast_column(audio_col, Audio(decode=False))
                except Exception:
                    audio_col = None
            for ex in ds:
                a_obj = ex.get(audio_col) if audio_col else None
                if a_obj is None:
                    for k, v in ex.items():
                        if isinstance(v, dict) and ("bytes" in v or "array" in v or "path" in v):
                            a_obj = v
                            break
                arr = decode_audio_safe(a_obj, target_sr=target_sr, min_sec=1.0, max_sec=20.0)
                if arr is None:
                    continue
                rms = float(np.sqrt(np.mean(arr ** 2)))
                if rms < 1e-4:
                    continue
                bank.append((arr / rms).astype(np.float32))
                loaded += 1
                if loaded >= per_src_cap or len(bank) >= max_clips:
                    break
            print(f"  Noise source [{tag}] ({repo}): loaded {loaded} real noise clips")
        except Exception as exc:
            print(f"  WARN: Noise source [{tag}] ({repo}) unavailable: {str(exc)[:140]}")
    if not bank:
        print("  NOTE: No real noise clips reachable; falling back to gentle synthetic pink room noise.")
    return bank

def _sample_noise_segment(n, noise_bank, rng):
    if not noise_bank:
        return _pink_noise_fallback(n, rng)
    clip = noise_bank[int(rng.integers(0, len(noise_bank)))]
    if clip.size >= n:
        start = int(rng.integers(0, clip.size - n + 1)) if clip.size > n else 0
        seg = clip[start : start + n]
    else:
        reps = (n // clip.size) + 1
        seg = np.tile(clip, reps)[:n]
    rms = float(np.sqrt(np.mean(seg ** 2))) + 1e-8
    return (seg / rms).astype(np.float32)

def mix_real_noise(x, noise_bank, snr_db, rng):
    sig_rms = float(np.sqrt(np.mean(x ** 2))) + 1e-8
    noise = _sample_noise_segment(len(x), noise_bank, rng)
    scale = sig_rms / (10.0 ** (snr_db / 20.0))
    return _norm_audio(x + noise * scale)

def apply_gentle_distant_room(x, noise_bank, rng, sr=16000, snr_db=None):
    y = np.asarray(x, dtype=np.float32).copy()
    if y.size < 800:
        return y
    # Gentle phone/room bandpass (keeps crisp speech intelligibility)
    sos = butter(2, [200 / (sr * 0.5), 4400 / (sr * 0.5)], btype="band", output="sos")
    y = sosfiltfilt(sos, y).astype(np.float32)
    # Soft early room reflection (15-42 ms)
    delay = int(sr * rng.uniform(0.015, 0.042))
    if delay < len(y):
        ref = np.zeros_like(y)
        ref[delay:] = y[:-delay] * float(rng.uniform(0.08, 0.20))
        y = y + ref
    snr = float(snr_db if snr_db is not None else rng.uniform(12.0, 22.0))
    return mix_real_noise(y, noise_bank, snr, rng)

def apply_mild_congestion(x, rng, sr=16000):
    # Mild realistic congestion (severity 0.25-0.55) instead of harsh 2100 Hz muffling
    y = np.asarray(x, dtype=np.float32).copy()
    if y.size < 800:
        return y
    sev = float(rng.uniform(0.25, 0.55))
    lp_hz = float(np.clip(4500 - 1500 * sev, 3100, 4600))
    sos_lp = butter(3, lp_hz / (sr * 0.5), btype="low", output="sos")
    y = sosfiltfilt(sos_lp, y).astype(np.float32)
    notch_hz = float(rng.uniform(1100, 1700))
    b_n, a_n = iirnotch(notch_hz / (sr * 0.5), Q=float(rng.uniform(1.6, 2.8)))
    notched = lfilter(b_n, a_n, y).astype(np.float32)
    y = ((1.0 - 0.45 * sev) * y + (0.45 * sev) * notched).astype(np.float32)
    return _norm_audio(y)

# --- Corpus streaming with graceful fallback ---
SOUTH_ASIAN_TERMS = (
    "india", "indian", "hindi", "tamil", "telugu", "kannada", "malayalam",
    "bengali", "bangla", "marathi", "gujarati", "punjabi", "urdu", "odia",
    "assamese", "sinhala", "nepali", "south asian", "en-in", "en_in",
)

def stream_speech(
    repo,
    config,
    split,
    text_keys,
    limit,
    tag,
    speaker_keys=("speaker_id", "speaker", "client_id"),
    is_accent=False,
    accent_filter_terms=None,
    scan_cap_override=None,
    gated=False,
    token=None,
):
    if gated and not token:
        print(f"  SKIP [gated, requires HF_TOKEN + accepted terms]: {repo} ({config}/{split})")
        return []
    items = []
    scan_cap = scan_cap_override or (limit * SCALE_CFG["edacc_scan_mult"] if accent_filter_terms else limit * 3)
    scanned = 0
    try:
        kwargs = {"split": split, "streaming": True}
        if token:
            kwargs["token"] = token
        ds = load_dataset(repo, config, **kwargs) if config is not None else load_dataset(repo, **kwargs)
        ds = ds.cast_column("audio", Audio(decode=False))
        for ex in ds:
            scanned += 1
            if accent_filter_terms:
                meta_blob = " ".join(
                    str(ex.get(k, "") or "") for k in ("l1", "accent", "raw_accent", "language", "locale")
                ).lower()
                if not any(t in meta_blob for t in accent_filter_terms):
                    if scanned >= scan_cap:
                        break
                    continue
            txt = ""
            for k in text_keys:
                if ex.get(k):
                    txt = str(ex[k]).strip()
                    break
            if not txt or len(txt) < 4 or len(txt) > 220:
                continue
            arr = decode_audio_safe(ex.get("audio"), target_sr=16000)
            if arr is None:
                continue
            raw_spk = ""
            for sk in speaker_keys:
                val = ex.get(sk)
                if val is not None and str(val).strip() != "":
                    raw_spk = str(val).strip()
                    break
            spk_id = f"{tag}:{raw_spk}" if raw_spk else f"{tag}:anon_{ex.get('id', scanned)}"
            items.append({
                "audio": arr,
                "text": txt,
                "source": tag,
                "speaker": spk_id,
                "is_accent": bool(is_accent),
                "duration": float(arr.size / 16000.0),
            })
            if len(items) >= limit or scanned >= scan_cap:
                break
        print(f"  Loaded {len(items):5d} clips from {repo} ({config or 'default'}/{split}) [scanned={scanned}]")
    except Exception as exc:
        msg = str(exc).replace("\n", " ")[:180]
        if gated or "gated" in msg.lower() or "401" in msg or "403" in msg:
            print(f"  SKIP [gated/auth required]: {repo} ({config}/{split}) -> {msg}")
        else:
            print(f"  WARN [fallback continuing]: {repo} ({config}/{split}) -> {msg}")
    return items

def split_by_speaker(items, fracs=(0.60, 0.15, 0.25), seed=42):
    by_spk = defaultdict(list)
    for it in items:
        by_spk[it["speaker"]].append(it)
    spks = sorted(by_spk.keys())
    random.Random(seed).shuffle(spks)
    n = len(spks)
    if n < 3:
        # Fallback if a tiny corpus yielded < 3 speakers: keep disjoint groups if possible
        return items, [], []
    n_tr = max(1, int(round(n * fracs[0])))
    n_va = max(1, int(round(n * fracs[1])))
    if n_tr + n_va >= n:
        n_tr = max(1, n - 2)
        n_va = 1
    tr_s, va_s, te_s = spks[:n_tr], spks[n_tr : n_tr + n_va], spks[n_tr + n_va :]
    tr = [x for s in tr_s for x in by_spk[s]]
    va = [x for s in va_s for x in by_spk[s]]
    te = [x for s in te_s for x in by_spk[s]]
    return tr, va, te

print(f"\n=== Loading Real Background Noise Bank (cap={NOISE_MAX_CLIPS}) ===")
noise_bank = load_real_noise_bank(max_clips=NOISE_MAX_CLIPS, target_sr=16000)

print(f"\n=== Loading Neutral Clean & Diverse English (LibriSpeech, scale={RESOLVED_SCALE}) ===")
neutral_cap = int(MAX_TRAIN_CLIPS * 0.55)
libri_100_cap = int(neutral_cap * (0.45 if SCALE_CFG["use_extra_corpora"] else 1.0))
libri_tr_raw = stream_speech(
    "openslr/librispeech_asr", "clean", "train.100", ["text"],
    limit=libri_100_cap, tag="libri_clean_100", is_accent=False
)
if SCALE_CFG["use_extra_corpora"]:
    libri_360_cap = int(neutral_cap * 0.40)
    libri_other_cap = max(0, neutral_cap - libri_100_cap - libri_360_cap)
    libri_tr_raw += stream_speech(
        "openslr/librispeech_asr", "clean", "train.360", ["text"],
        limit=libri_360_cap, tag="libri_clean_360", is_accent=False
    )
    if libri_other_cap > 0:
        libri_tr_raw += stream_speech(
            "openslr/librispeech_asr", "other", "train.500", ["text"],
            limit=libri_other_cap, tag="libri_other_500", is_accent=False
        )
libri_va_raw = stream_speech(
    "openslr/librispeech_asr", "clean", "validation", ["text"],
    limit=max(160, MAX_VAL_CLIPS // 2), tag="libri_clean_va", is_accent=False
)
libri_te_raw = stream_speech(
    "openslr/librispeech_asr", "clean", "test", ["text"],
    limit=max(TEST_CLEAN_CLIPS + TEST_NOISY_CLIPS, 260), tag="libri_clean_te", is_accent=False
)
# Normalize LibriSpeech speaker namespace so train/val/test speaker IDs match for leak check
for pool in (libri_tr_raw, libri_va_raw, libri_te_raw):
    for it in pool:
        it["speaker"] = "libri:" + it["speaker"].split(":", 1)[1]

print("\n=== Loading Real Indian English & Accented English ===")
accent_train_pool, accent_val_pool, accent_test_pool = [], [], []
accent_budget = int(MAX_TRAIN_CLIPS * 0.55)

# 1. Optional gated Indian/accented English corpora (only attempted if HF_TOKEN is set)
#    Status probed via HF API: ai4bharat/Svarah (gated=auto), ai4bharat/IndicVoices (gated=auto),
#    MagicLuke/l2-arctic (gated=manual), mozilla-foundation/common_voice_17_0 (gated), KoelLabs/L2Arctic (gated).
if HF_TOKEN:
    sv_raw = stream_speech(
        "ai4bharat/Svarah", None, "test", ["text", "transcription", "sentence"],
        limit=min(2500, max(500, accent_budget // 5)), tag="svarah_en_in",
        is_accent=True, gated=True, token=HF_TOKEN
    )
    if sv_raw:
        str_, sva, ste = split_by_speaker(sv_raw, (0.65, 0.15, 0.20), seed=SEED)
        accent_train_pool += str_; accent_val_pool += sva; accent_test_pool += ste
    iv_tr = stream_speech(
        "ai4bharat/IndicVoices", "english", "train", ["text", "normalized", "transcription"],
        limit=min(4000, max(600, accent_budget // 4)), tag="indicvoices_en",
        is_accent=True, gated=True, token=HF_TOKEN
    )
    if iv_tr:
        itr, iva, ite = split_by_speaker(iv_tr, (0.65, 0.15, 0.20), seed=SEED + 1)
        accent_train_pool += itr; accent_val_pool += iva; accent_test_pool += ite
    cv_tr = stream_speech(
        "mozilla-foundation/common_voice_17_0", "en", "train", ["sentence"],
        limit=min(3000, max(450, accent_budget // 5)), tag="cv17_en_in",
        is_accent=True, accent_filter_terms=SOUTH_ASIAN_TERMS,
        gated=True, token=HF_TOKEN
    )
    if cv_tr:
        ctr, cva, cte = split_by_speaker(cv_tr, (0.65, 0.15, 0.20), seed=SEED + 2)
        accent_train_pool += ctr; accent_val_pool += cva; accent_test_pool += cte
    for l2_repo, l2_tag in [("MagicLuke/l2-arctic", "l2_arctic_mirror"), ("KoelLabs/L2Arctic", "koellabs_l2")]:
        l2_raw = stream_speech(
            l2_repo, None, "train", ["text", "transcript", "sentence"],
            limit=min(1500, max(300, accent_budget // 8)), tag=l2_tag,
            is_accent=True, accent_filter_terms=SOUTH_ASIAN_TERMS,
            gated=True, token=HF_TOKEN
        )
        if l2_raw:
            ltr, lva, lte = split_by_speaker(l2_raw, (0.60, 0.15, 0.25), seed=SEED + 3)
            accent_train_pool += ltr; accent_val_pool += lva; accent_test_pool += lte
            break
else:
    print("  NOTE: Gated corpora skipped (no HF_TOKEN): ai4bharat/Svarah (gated=auto), ai4bharat/IndicVoices (gated=auto),")
    print("        MagicLuke/l2-arctic (gated=manual), mozilla-foundation/common_voice_17_0, KoelLabs/L2Arctic.")
    print("        Streaming public non-gated real Indian/accented/diverse English corpora instead!")

# 2. Non-gated Google FLEURS Indian English (en_in) — real Indian English with speaker_id
fl_tr = stream_speech(
    "google/fleurs", "en_in", "train", ["transcription", "raw_transcription"],
    limit=min(3200, int(MAX_TRAIN_CLIPS * 0.45)), tag="fleurs_en_in", is_accent=True
)
fl_va = stream_speech(
    "google/fleurs", "en_in", "validation", ["transcription", "raw_transcription"],
    limit=max(160, MAX_VAL_CLIPS // 2), tag="fleurs_en_in", is_accent=True
)
fl_te = stream_speech(
    "google/fleurs", "en_in", "test", ["transcription", "raw_transcription"],
    limit=max(TEST_ACCENT_CLIPS + 120, 220), tag="fleurs_en_in", is_accent=True
)
accent_train_pool += fl_tr
accent_val_pool += fl_va
accent_test_pool += fl_te

# 3. Non-gated EdAcc (real international accented English conversations, South Asian L1 well-sampled via raised scan_cap)
ed_limit = 1200 if SCALE_CFG["use_extra_corpora"] else 350
ed_scan_cap = 10000 if SCALE_CFG["use_extra_corpora"] else ed_limit * SCALE_CFG["edacc_scan_mult"]
ed_val_raw = stream_speech(
    "edinburghcstr/edacc", None, "validation", ["text"],
    limit=ed_limit, tag="edacc_south_asian", is_accent=True,
    accent_filter_terms=SOUTH_ASIAN_TERMS, scan_cap_override=ed_scan_cap
)
ed_te_raw = stream_speech(
    "edinburghcstr/edacc", None, "test", ["text"],
    limit=ed_limit, tag="edacc_south_asian", is_accent=True,
    accent_filter_terms=SOUTH_ASIAN_TERMS, scan_cap_override=ed_scan_cap
)
ed_all = ed_val_raw + ed_te_raw
if len(ed_all) < (400 if SCALE_CFG["use_extra_corpora"] else 80):
    print("  NOTE: Adding broader non-gated EdAcc international accents to bolster accented volume.")
    ed_all += stream_speech(
        "edinburghcstr/edacc", None, "validation", ["text"],
        limit=1500 if SCALE_CFG["use_extra_corpora"] else 300,
        tag="edacc_intl", is_accent=True
    )
if ed_all:
    for it in ed_all:
        raw_s = it["speaker"].split(":", 1)[1]
        it["speaker"] = f"edacc:{raw_s}"
    etr, eva, ete = split_by_speaker(ed_all, (0.60, 0.15, 0.25), seed=SEED + 4)
    accent_train_pool += etr
    accent_val_pool += eva
    accent_test_pool += ete

# 4. Non-gated VoxPopuli EN (European/global accented English) — enabled in large/max or if pool thin
if SCALE_CFG["use_extra_corpora"] or len(accent_train_pool) < int(accent_budget * 0.55):
    vp_cap = int(MAX_TRAIN_CLIPS * (0.28 if RESOLVED_SCALE == "max" else 0.22))
    vp_raw = stream_speech(
        "facebook/voxpopuli", "en", "train", ["normalized_text", "raw_text"],
        limit=vp_cap, tag="voxpopuli_en", is_accent=True
    )
    if vp_raw:
        vtr, vva, vte = split_by_speaker(vp_raw, (0.75, 0.10, 0.15), seed=SEED + 5)
        accent_train_pool += vtr
        accent_val_pool += vva
        accent_test_pool += vte

# 5. Non-gated MLCommons People's Speech (diverse real-world conversational English) in large/max or fallback
if SCALE_CFG["use_extra_corpora"] or len(accent_train_pool) + len(libri_tr_raw) < int(MAX_TRAIN_CLIPS * 0.85):
    ps_cap = max(1200, MAX_TRAIN_CLIPS - len(accent_train_pool) - len(libri_tr_raw))
    ps_cfg = "clean" if RESOLVED_SCALE == "max" else "microset"
    ps_raw = stream_speech(
        "MLCommons/peoples_speech", ps_cfg, "train", ["text"],
        limit=ps_cap, tag=f"peoples_speech_{ps_cfg}", is_accent=False
    )
    if not ps_raw and ps_cfg == "microset":
        ps_raw = stream_speech(
            "MLCommons/peoples_speech", "clean", "train", ["text"],
            limit=ps_cap, tag="peoples_speech_clean", is_accent=False
        )
    if ps_raw:
        libri_tr_raw += ps_raw

# --- Enforce STRICT speaker-disjoint splits across train / val / test ---
rng_py.shuffle(libri_te_raw)
rng_py.shuffle(accent_test_pool)

test_clean_items = libri_te_raw[:TEST_CLEAN_CLIPS]
test_clean_noisy_src = libri_te_raw[TEST_CLEAN_CLIPS : TEST_CLEAN_CLIPS + (TEST_NOISY_CLIPS // 2)]
test_accent_real_items = accent_test_pool[:TEST_ACCENT_CLIPS]
test_accent_noisy_src = accent_test_pool[TEST_ACCENT_CLIPS : TEST_ACCENT_CLIPS + (TEST_NOISY_CLIPS - len(test_clean_noisy_src))]

if len(test_clean_noisy_src) + len(test_accent_noisy_src) < min(40, TEST_NOISY_CLIPS):
    # Reuse held-out test speakers ONLY (never train/val!) if pool was small
    test_noisy_src = (test_clean_items[: TEST_NOISY_CLIPS // 2] + test_accent_real_items[: TEST_NOISY_CLIPS // 2])
else:
    test_noisy_src = test_clean_noisy_src + test_accent_noisy_src

test_speakers = {it["speaker"] for it in (test_clean_items + test_accent_real_items + test_noisy_src)}
val_raw = [it for it in (libri_va_raw + accent_val_pool) if it["speaker"] not in test_speakers]
rng_py.shuffle(val_raw)
val_items = val_raw[:MAX_VAL_CLIPS]
val_speakers = {it["speaker"] for it in val_items}

blocked_speakers = test_speakers | val_speakers
train_clean_pool = [it for it in libri_tr_raw if it["speaker"] not in blocked_speakers]
train_accent_pool = [it for it in accent_train_pool if it["speaker"] not in blocked_speakers]

# Add optional personal user clips cleanly (upweighted 3x-5x by scale so 30-60 clips move the needle!)
user_train_repeated = user_clips["train"] * USER_CLIP_REPEAT if user_clips["train"] else []
if user_clips["val"]:
    val_items = val_items + user_clips["val"]
user_holdout_items = list(user_clips["user_holdout"])

# Balance training mix ~50% real-accent / ~50% neutral clean (capped at MAX_TRAIN_CLIPS)
# Personal user clips are ALWAYS kept inside the mix (never dropped by shuffle truncation!).
rng_py.shuffle(train_clean_pool)
rng_py.shuffle(train_accent_pool)
pub_budget = max(0, MAX_TRAIN_CLIPS - len(user_train_repeated))
target_accent = min(len(train_accent_pool), pub_budget // 2)
target_clean = min(len(train_clean_pool), pub_budget - target_accent)
if target_accent + target_clean < pub_budget and len(train_accent_pool) > target_accent:
    target_accent = min(len(train_accent_pool), pub_budget - target_clean)
elif target_accent + target_clean < pub_budget and len(train_clean_pool) > target_clean:
    target_clean = min(len(train_clean_pool), pub_budget - target_accent)
train_raw_items = train_clean_pool[:target_clean] + train_accent_pool[:target_accent] + user_train_repeated
rng_py.shuffle(train_raw_items)

# Safety assertions (ignore synthetic user_owner:0 only between user train/val/holdout, which are utterance-disjoint by user metadata)
pub_tr_spk = {it["speaker"] for it in train_raw_items if not it["speaker"].startswith("user_owner:")}
pub_va_spk = {it["speaker"] for it in val_items if not it["speaker"].startswith("user_owner:")}
pub_te_spk = {it["speaker"] for it in (test_clean_items + test_accent_real_items + test_noisy_src)}
assert pub_tr_spk.isdisjoint(pub_va_spk), f"Speaker leak train/val: {len(pub_tr_spk & pub_va_spk)}"
assert pub_tr_spk.isdisjoint(pub_te_spk), f"Speaker leak train/test: {len(pub_tr_spk & pub_te_spk)}"
assert pub_va_spk.isdisjoint(pub_te_spk), f"Speaker leak val/test: {len(pub_va_spk & pub_te_spk)}"

if len(train_raw_items) < 100 or len(test_clean_items) < 15 or len(test_accent_real_items) < 15:
    raise RuntimeError(
        f"Insufficient real speech loaded (train={len(train_raw_items)}, "
        f"test_clean={len(test_clean_items)}, test_accent_real={len(test_accent_real_items)}). "
        "Check Colab internet access."
    )

# Pre-assign exact deterministic augmentation quotas so >= 50% stay UNCORRUPTED!
n_tr_total = len(train_raw_items)
n_clean_keep = int(np.ceil(n_tr_total * max(0.50, CLEAN_KEEP_FRACTION)))
n_rem = n_tr_total - n_clean_keep
n_noise = int(round(n_rem * 0.48))
n_room = int(round(n_rem * 0.28))
n_cong = max(0, n_rem - n_noise - n_room)
aug_modes = (
    ["clean"] * n_clean_keep
    + ["real_noise"] * n_noise
    + ["distant_room"] * n_room
    + ["mild_congestion"] * n_cong
)
rng_py.shuffle(aug_modes)

actual_clean_frac = sum(1 for m in aug_modes if m == "clean") / max(len(aug_modes), 1)
assert actual_clean_frac >= 0.50, f"Clean/uncorrupted fraction {actual_clean_frac:.3f} < 0.50!"

# Build deterministic noisy test split (gentle-to-moderate real noise + soft room effect)
noisy_rng = np.random.default_rng(2026)
test_noisy_items = []
for it in test_noisy_src[:TEST_NOISY_CLIPS]:
    noisy_wav = apply_gentle_distant_room(
        it["audio"], noise_bank, noisy_rng, sr=16000, snr_db=float(noisy_rng.uniform(9.0, 16.0))
    )
    test_noisy_items.append({
        "audio": noisy_wav,
        "text": it["text"],
        "source": f"noisy_{it['source']}",
        "speaker": it["speaker"],
        "is_accent": it["is_accent"],
        "duration": float(noisy_wav.size / 16000.0),
    })

# Save exact evaluation WAVs to disk so Cell 4 & Cell 6 benchmark bit-for-bit identical audio!
EVAL_SPLITS = {
    "test_clean": test_clean_items,
    "test_accent_real": test_accent_real_items,
    "test_noisy": test_noisy_items,
}
if user_holdout_items:
    EVAL_SPLITS["user_holdout"] = user_holdout_items

EVAL_WAV_MANIFEST = {}
for sp_name, sp_items in EVAL_SPLITS.items():
    sp_dir = EVAL_WAV_DIR / sp_name
    sp_dir.mkdir(parents=True, exist_ok=True)
    rows = []
    for i, it in enumerate(sp_items):
        wp = sp_dir / f"{i:04d}.wav"
        sf.write(str(wp), it["audio"], 16000, subtype="PCM_16")
        rows.append({"wav": str(wp), "text": it["text"], "source": it["source"], "duration": it["duration"]})
    EVAL_WAV_MANIFEST[sp_name] = rows

def _count_sources(items):
    d = defaultdict(int)
    for it in items:
        d[it["source"]] += 1
    return dict(sorted(d.items()))

def _hours_by_source(items):
    d = defaultdict(float)
    for it in items:
        d[it["source"]] += float(it.get("duration", 0.0)) / 3600.0
    return {k: round(v, 2) for k, v in sorted(d.items())}

def _total_hours(items):
    return round(sum(float(it.get("duration", 0.0)) for it in items) / 3600.0, 2)

# Clean HF streaming cache/temp dirs so Colab disk never fills up on large/max runs
import gc, shutil
hf_tmp_cache = Path.home() / ".cache" / "huggingface" / "datasets"
if hf_tmp_cache.exists():
    shutil.rmtree(hf_tmp_cache, ignore_errors=True)
gc.collect()
disk_free_gb = round(shutil.disk_usage("/content").free / (1024 ** 3), 1)

DATASET_SUMMARY = {
    "dataset_scale_requested": DATASET_SCALE,
    "dataset_scale_resolved": RESOLVED_SCALE,
    "noise_clips_real": len(noise_bank),
    "clean_keep_fraction_actual": round(actual_clean_frac, 4),
    "aug_mode_counts": {m: aug_modes.count(m) for m in ("clean", "real_noise", "distant_room", "mild_congestion")},
    "train_total": len(train_raw_items),
    "train_hours": _total_hours(train_raw_items),
    "train_sources": _count_sources(train_raw_items),
    "train_source_hours": _hours_by_source(train_raw_items),
    "val_total": len(val_items),
    "val_hours": _total_hours(val_items),
    "val_sources": _count_sources(val_items),
    "eval_counts": {k: len(v) for k, v in EVAL_SPLITS.items()},
    "eval_hours": {k: _total_hours(v) for k, v in EVAL_SPLITS.items()},
    "eval_sources": {k: _count_sources(v) for k, v in EVAL_SPLITS.items()},
    "speaker_counts_public": {"train": len(pub_tr_spk), "val": len(pub_va_spk), "test": len(pub_te_spk)},
    "speaker_disjoint_verified": True,
    "user_clip_repeat_factor": USER_CLIP_REPEAT if user_clips["train"] else 0,
    "user_upload": user_upload_info,
    "disk_free_gb_after_load": disk_free_gb,
}
print("\n=== DATASET & SPEAKER-DISJOINT SPLIT SUMMARY ===")
print(json.dumps(DATASET_SUMMARY, indent=2))
"""


CELL_4_CODE = r"""
# Cell 4: Side-by-side baseline sherpa-onnx CPU benchmark on identical WAVs
# Models:
#   1. moonshine-base-en-quantized (current default)
#   2. moonshine-tiny-en-quantized
#   3. openai/whisper-base.en (INT8)
#   4. distil-whisper/distil-small.en (INT8, fallback whisper-small.en INT8)
#   5. SenseVoice-Small INT8 (if reachable)
import json
import re
import shutil
import subprocess
import sys
import tarfile
import time
import urllib.request
from pathlib import Path
import jiwer
import numpy as np
import sherpa_onnx
import soundfile as sf
from huggingface_hub import snapshot_download

BASELINE_DIR = WORK / "baselines"
BASELINE_DIR.mkdir(parents=True, exist_ok=True)
BASE_CACHE = {}  # key -> {"metrics": ..., "dir": Path, "kind": str}

def norm_asr_text(s: str) -> str:
    s = re.sub(r"<\|[^>]+\|>", " ", str(s or ""))  # strip SenseVoice rich tags if emitted
    s = s.lower()
    s = re.sub(r"[^a-z0-9' ]+", " ", s)
    return " ".join(s.split())

def compute_asr_metrics(refs, hyps, latency_ms, durations):
    pairs = [(norm_asr_text(r), norm_asr_text(h)) for r, h in zip(refs, hyps) if norm_asr_text(r)]
    if not pairs:
        return {"wer": 1.0, "cer": 1.0, "mean_ms": 0.0, "p95_ms": 0.0, "rtf_cpu": 0.0, "n_clips": 0}
    r_list = [p[0] for p in pairs]
    h_list = [p[1] for p in pairs]
    tot_dur = max(float(np.sum(durations)), 1e-6)
    tot_sec = float(np.sum(latency_ms)) / 1000.0
    return {
        "wer": round(float(jiwer.wer(r_list, h_list)), 4),
        "cer": round(float(jiwer.cer(r_list, h_list)), 4),
        "mean_ms": round(float(np.mean(latency_ms)), 1),
        "p95_ms": round(float(np.percentile(latency_ms, 95)), 1),
        "rtf_cpu": round(tot_sec / tot_dur, 4),
        "n_clips": len(pairs),
    }

def dir_size_mib(path: Path) -> float:
    total = sum(p.stat().st_size for p in path.rglob("*") if p.is_file())
    return round(total / (1024 * 1024), 2)

def eval_sherpa_recognizer(rec, model_label: str, model_dir: Path, kind: str):
    per_split = {}
    all_r, all_h, all_ms, all_dur = [], [], [], []
    for sp_name, rows in EVAL_WAV_MANIFEST.items():
        refs, hyps, ms, durs = [], [], [], []
        for row in rows:
            audio, sr = sf.read(row["wav"], dtype="float32", always_2d=True)
            audio = audio[:, 0]
            s = rec.create_stream()
            s.accept_waveform(sr, audio)
            t0 = time.perf_counter()
            rec.decode_stream(s)
            dt_ms = (time.perf_counter() - t0) * 1000.0
            ms.append(dt_ms)
            hyps.append(s.result.text.strip())
            refs.append(row["text"])
            durs.append(float(row["duration"]))
        per_split[sp_name] = compute_asr_metrics(refs, hyps, ms, durs)
        all_r.extend(refs); all_h.extend(hyps); all_ms.extend(ms); all_dur.extend(durs)
    per_split["overall"] = compute_asr_metrics(all_r, all_h, all_ms, all_dur)
    entry = {
        "model": model_label,
        "kind": kind,
        "size_mib": dir_size_mib(model_dir),
        "splits": per_split,
    }
    print(
        f"  [{model_label:28s}] "
        f"clean={per_split['test_clean']['wer']*100:5.2f}% | "
        f"accent={per_split['test_accent_real']['wer']*100:5.2f}% | "
        f"noisy={per_split['test_noisy']['wer']*100:5.2f}% | "
        f"mean={per_split['overall']['mean_ms']:6.1f}ms | "
        f"p95={per_split['overall']['p95_ms']:6.1f}ms | "
        f"RTF={per_split['overall']['rtf_cpu']:.3f} | "
        f"size={entry['size_mib']:.1f}MiB"
    )
    if "user_holdout" in per_split:
        uh = per_split["user_holdout"]
        print(f"      user_holdout: WER={uh['wer']*100:.2f}% CER={uh['cer']*100:.2f}% mean={uh['mean_ms']:.1f}ms")
    return entry

def _download_tar_bz2(url: str, dest_dir: Path) -> Path:
    dest_dir.mkdir(parents=True, exist_ok=True)
    tar_p = dest_dir.parent / (dest_dir.name + ".tar.bz2")
    if not tar_p.exists():
        urllib.request.urlretrieve(url, tar_p)
    if not any(dest_dir.iterdir()):
        with tarfile.open(tar_p, "r:bz2") as tf:
            tf.extractall(dest_dir)
    return dest_dir

def _stage_files(files_to_copy, out_dir: Path) -> Path:
    if out_dir.exists():
        shutil.rmtree(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    for fp in files_to_copy:
        shutil.copy2(fp, out_dir / fp.name)
    return out_dir

def _cleanup_download(raw_dir: Path) -> None:
    tar_p = raw_dir.parent / (raw_dir.name + ".tar.bz2")
    if tar_p.exists():
        tar_p.unlink(missing_ok=True)
    if raw_dir.exists():
        shutil.rmtree(raw_dir, ignore_errors=True)

def bench_moonshine_baseline(label: str, url: str):
    if not hasattr(sherpa_onnx.OfflineRecognizer, "from_moonshine_v2"):
        print(f"  SKIP {label}: installed sherpa-onnx lacks from_moonshine_v2.")
        return
    raw_d = _download_tar_bz2(url, BASELINE_DIR / f"raw_{label}")
    enc = next(raw_d.rglob("encoder_model.ort"), None) or next(raw_d.rglob("*encoder*.onnx"))
    dec = next(raw_d.rglob("decoder_model_merged.ort"), None) or next(raw_d.rglob("*decoder*.onnx"))
    tok = next(raw_d.rglob("tokens.txt"))
    staged = _stage_files([enc, dec, tok], BASELINE_DIR / label)
    _cleanup_download(raw_d)
    rec = sherpa_onnx.OfflineRecognizer.from_moonshine_v2(
        encoder=str(staged / enc.name),
        decoder=str(staged / dec.name),
        tokens=str(staged / tok.name),
        num_threads=BENCH_THREADS,
        provider="cpu",
    )
    res = eval_sherpa_recognizer(rec, label, staged, "moonshine_v2")
    del rec
    BASE_CACHE[label] = {"metrics": res, "dir": staged, "kind": "moonshine_v2"}

def bench_hf_whisper_int8(label: str, hf_repo: str, export_fallback_tag: str = ""):
    dl_dir = BASELINE_DIR / f"raw_{label}"
    enc = dec = tok = None
    try:
        snapshot_download(
            repo_id=hf_repo,
            local_dir=str(dl_dir),
            allow_patterns=["*encoder.int8.onnx", "*decoder.int8.onnx", "*tokens.txt"],
        )
        enc = next(dl_dir.rglob("*encoder.int8.onnx"), None)
        dec = next(dl_dir.rglob("*decoder.int8.onnx"), None)
        tok = next(dl_dir.rglob("*tokens.txt"), None)
    except Exception as exc:
        print(f"  NOTE: HF pre-exported {hf_repo} unavailable ({str(exc)[:120]}).")

    if (enc is None or dec is None or tok is None) and export_fallback_tag:
        print(f"  Falling back to local sherpa-onnx export for stock whisper {export_fallback_tag}...")
        so_dir = Path("/content/sherpa-onnx")
        if not (so_dir / "scripts/whisper/export-onnx.py").exists():
            subprocess.check_call(["git", "clone", "--depth", "1", "https://github.com/k2-fsa/sherpa-onnx.git", str(so_dir)])
        exp_dir = so_dir / "scripts/whisper"
        exp_py = exp_dir / "export-onnx.py"
        wrap_py = WORK / f"export_stock_{export_fallback_tag}.py"
        wrap_py.write_text(
            "\n".join([
                "import runpy, sys, torch",
                "_orig = torch.onnx.export",
                "def _legacy(*a, **kw):",
                "    kw.setdefault('dynamo', False)",
                "    try: return _orig(*a, **kw)",
                "    except TypeError: kw.pop('dynamo', None); return _orig(*a, **kw)",
                "torch.onnx.export = _legacy",
                f"sys.argv = [r'{exp_py}', '--model', '{export_fallback_tag}']",
                f"runpy.run_path(r'{exp_py}', run_name='__main__')",
            ]) + "\n",
            encoding="utf-8",
        )
        subprocess.check_call([sys.executable, str(wrap_py)], cwd=str(exp_dir))
        enc = exp_dir / f"{export_fallback_tag}-encoder.int8.onnx"
        dec = exp_dir / f"{export_fallback_tag}-decoder.int8.onnx"
        tok = exp_dir / f"{export_fallback_tag}-tokens.txt"

    if not (enc and dec and tok and enc.exists() and dec.exists() and tok.exists()):
        raise FileNotFoundError(f"Could not obtain INT8 ONNX files for {label}")

    staged = _stage_files([enc, dec, tok], BASELINE_DIR / label)
    _cleanup_download(dl_dir)
    rec = sherpa_onnx.OfflineRecognizer.from_whisper(
        encoder=str(staged / enc.name),
        decoder=str(staged / dec.name),
        tokens=str(staged / tok.name),
        language="en",
        task="transcribe",
        num_threads=BENCH_THREADS,
        provider="cpu",
    )
    res = eval_sherpa_recognizer(rec, label, staged, "whisper_int8")
    del rec
    BASE_CACHE[label] = {"metrics": res, "dir": staged, "kind": "whisper_int8"}

def bench_sense_voice(label: str):
    if not hasattr(sherpa_onnx.OfflineRecognizer, "from_sense_voice"):
        print(f"  SKIP {label}: installed sherpa-onnx lacks from_sense_voice.")
        return
    raw_d = BASELINE_DIR / f"raw_{label}"
    model_f = tok_f = None
    # Prefer the compact 2025-09-09 int8 tarball (~158 MiB) before HF mirror or legacy 1.05 GB tarball
    for sv_url, sv_tag in [
        ("https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09.tar.bz2", "int8-2025-09-09 (~158 MiB)"),
    ]:
        try:
            _download_tar_bz2(sv_url, raw_d)
            model_f = next(raw_d.rglob("model.int8.onnx"), None)
            tok_f = next(raw_d.rglob("tokens.txt"), None)
            if model_f and tok_f:
                print(f"  Loaded SenseVoice {sv_tag}")
                break
        except Exception as exc:
            print(f"  NOTE: SenseVoice {sv_tag} unavailable ({str(exc)[:120]}); trying HF mirror...")
    if model_f is None or tok_f is None:
        try:
            snapshot_download(
                repo_id="csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17",
                local_dir=str(raw_d),
                allow_patterns=["model.int8.onnx", "tokens.txt"],
            )
            model_f = next(raw_d.rglob("model.int8.onnx"), None)
            tok_f = next(raw_d.rglob("tokens.txt"), None)
        except Exception as exc:
            print(f"  NOTE: SenseVoice HF mirror unavailable ({str(exc)[:120]}); trying legacy 1.05 GB tarball...")
    if model_f is None or tok_f is None:
        _download_tar_bz2(
            "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17.tar.bz2",
            raw_d,
        )
        model_f = next(raw_d.rglob("model.int8.onnx"), None)
        tok_f = next(raw_d.rglob("tokens.txt"), None)
    if not (model_f and tok_f):
        raise FileNotFoundError("Missing model.int8.onnx or tokens.txt for SenseVoice-Small")
    staged = _stage_files([model_f, tok_f], BASELINE_DIR / label)
    _cleanup_download(raw_d)
    rec = sherpa_onnx.OfflineRecognizer.from_sense_voice(
        model=str(staged / model_f.name),
        tokens=str(staged / tok_f.name),
        language="en",
        use_itn=True,
        num_threads=BENCH_THREADS,
        provider="cpu",
    )
    res = eval_sherpa_recognizer(rec, label, staged, "sense_voice_int8")
    del rec
    BASE_CACHE[label] = {"metrics": res, "dir": staged, "kind": "sense_voice_int8"}

print("=== Running Side-by-Side Baseline sherpa-onnx CPU Benchmarks ===")
print(f"Threads={BENCH_THREADS} | Splits={list(EVAL_WAV_MANIFEST.keys())}\n")

for fn, args in [
    (bench_moonshine_baseline, ("moonshine-base-en-quantized", "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-moonshine-base-en-quantized-2026-02-27.tar.bz2")),
    (bench_moonshine_baseline, ("moonshine-tiny-en-quantized", "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27.tar.bz2")),
    (bench_hf_whisper_int8, ("whisper-base.en-int8", "csukuangfj/sherpa-onnx-whisper-base.en", "base.en")),
]:
    try:
        fn(*args)
    except Exception as exc:
        print(f"  WARN: baseline {args[0]} failed: {exc}")

# Try distil-small.en first, fall back to whisper-small.en if unavailable
try:
    bench_hf_whisper_int8("whisper-distil-small.en-int8", "csukuangfj/sherpa-onnx-whisper-distil-small.en", "")
except Exception as exc:
    print(f"  WARN: distil-small.en failed ({exc}); trying whisper-small.en INT8...")
    try:
        bench_hf_whisper_int8("whisper-small.en-int8", "csukuangfj/sherpa-onnx-whisper-small.en", "small.en")
    except Exception as exc2:
        print(f"  WARN: whisper-small.en fallback also failed: {exc2}")

# If user selected WHISPER_ID=openai/whisper-small.en, ensure matching stock INT8 baseline exists
if WHISPER_TAG == "small.en" and "whisper-small.en-int8" not in BASE_CACHE:
    try:
        bench_hf_whisper_int8("whisper-small.en-int8", "csukuangfj/sherpa-onnx-whisper-small.en", "small.en")
    except Exception as exc:
        print(f"  WARN: matching stock whisper-small.en-int8 failed: {exc}")

try:
    bench_sense_voice("sense-voice-small-int8")
except Exception as exc:
    print(f"  WARN: sense-voice-small-int8 failed: {exc}")

print(f"\nCompleted {len(BASE_CACHE)} baseline CPU benchmarks: {list(BASE_CACHE.keys())}")
"""


CELL_5_CODE = r"""
# Cell 5: Finetune Whisper (configurable WHISPER_ID, optional LoRA or full)
# Uses strict T4 fp16 / L4-A100 bf16 precision guard, SpecAugment, cosine LR,
# warmup, label smoothing 0.05, early stopping on val WER, and >= 50% clean/accent audio.
import gc
import inspect
import json
import math
import shutil
from dataclasses import dataclass
from typing import Any
import jiwer
import numpy as np
import torch
from peft import LoraConfig, get_peft_model
from transformers import (
    EarlyStoppingCallback,
    Seq2SeqTrainer,
    Seq2SeqTrainingArguments,
    WhisperForConditionalGeneration,
    WhisperProcessor,
)

processor = WhisperProcessor.from_pretrained(WHISPER_ID, language="en", task="transcribe")
tok_w = processor.tokenizer
fe_w = processor.feature_extractor

def eval_hf_whisper_splits(model, eval_splits: dict, tag: str):
    prev_cache = model.config.use_cache
    model.config.use_cache = True
    model.eval().to("cuda")
    out = {}
    all_r, all_h = [], []
    # Run generate() in float32 on CUDA for zero fp16 overflow risk on T4 during eval
    for sp_name, sp_items in eval_splits.items():
        refs, hyps = [], []
        for i in range(0, len(sp_items), 16):
            ch = sp_items[i : i + 16]
            inp = fe_w([c["audio"] for c in ch], sampling_rate=16000, return_tensors="pt").input_features.to("cuda")
            with torch.no_grad():
                ids = model.generate(inp, max_new_tokens=96)
            hyps.extend(tok_w.batch_decode(ids, skip_special_tokens=True))
            refs.extend([c["text"] for c in ch])
        pairs = [(norm_asr_text(r), norm_asr_text(h)) for r, h in zip(refs, hyps) if norm_asr_text(r)]
        wer_v = float(jiwer.wer([p[0] for p in pairs], [p[1] for p in pairs])) if pairs else 1.0
        cer_v = float(jiwer.cer([p[0] for p in pairs], [p[1] for p in pairs])) if pairs else 1.0
        out[sp_name] = {"wer": round(wer_v, 4), "cer": round(cer_v, 4), "n_clips": len(pairs)}
        all_r.extend(refs); all_h.extend(hyps)
    pairs = [(norm_asr_text(r), norm_asr_text(h)) for r, h in zip(all_r, all_h) if norm_asr_text(r)]
    out["overall"] = {
        "wer": round(float(jiwer.wer([p[0] for p in pairs], [p[1] for p in pairs])), 4) if pairs else 1.0,
        "cer": round(float(jiwer.cer([p[0] for p in pairs], [p[1] for p in pairs])), 4) if pairs else 1.0,
        "n_clips": len(pairs),
    }
    model.config.use_cache = prev_cache
    print(f"  [{tag}] " + " | ".join(f"{k}={v['wer']*100:.2f}%" for k, v in out.items()))
    return out

w_model = WhisperForConditionalGeneration.from_pretrained(WHISPER_ID)
w_model.generation_config.forced_decoder_ids = None
w_model.generation_config.suppress_tokens = []
w_model.config.forced_decoder_ids = None
w_model.config.suppress_tokens = []
if hasattr(w_model.config, "apply_spec_augment"):
    w_model.config.apply_spec_augment = True
    w_model.config.mask_time_prob = 0.05
    w_model.config.mask_feature_prob = 0.04
w_model.config.use_cache = False

print(f"Evaluating stock HF {WHISPER_ID} on held-out test splits...")
STOCK_HF_METRICS = eval_hf_whisper_splits(w_model, EVAL_SPLITS, f"stock_hf_{WHISPER_TAG}")

if USE_LORA:
    if ENABLE_GRAD_CHECKPOINTING:
        w_model.enable_input_require_grads()
    lora_cfg = LoraConfig(
        r=16,
        lora_alpha=32,
        target_modules=["q_proj", "k_proj", "v_proj", "out_proj"],
        lora_dropout=0.05,
        bias="none",
    )
    w_model = get_peft_model(w_model, lora_cfg)
    w_model.print_trainable_parameters()

class BalancedAccentWhisperDS(torch.utils.data.Dataset):
    def __init__(self, items, modes, noise_bank, augment=True, seed=42):
        self.items = items
        self.modes = modes
        self.noise_bank = noise_bank
        self.augment = augment
        self.seed = seed

    def __len__(self):
        return len(self.items)

    def __getitem__(self, idx):
        it = self.items[idx]
        wav = it["audio"]
        if self.augment and self.modes is not None:
            mode = self.modes[idx]
            rng = np.random.default_rng(self.seed + idx)
            if mode == "real_noise":
                wav = mix_real_noise(wav, self.noise_bank, snr_db=float(rng.uniform(12.0, 24.0)), rng=rng)
            elif mode == "distant_room":
                wav = apply_gentle_distant_room(wav, self.noise_bank, rng, sr=16000, snr_db=float(rng.uniform(12.0, 22.0)))
            elif mode == "mild_congestion":
                wav = apply_mild_congestion(wav, rng, sr=16000)
        feats = fe_w(wav, sampling_rate=16000).input_features[0]
        labels = tok_w(it["text"]).input_ids[:448]
        return {"input_features": feats, "labels": labels}

@dataclass
class SpeechSeq2SeqCollator:
    proc: Any
    def __call__(self, features):
        batch = self.proc.feature_extractor.pad(
            [{"input_features": f["input_features"]} for f in features], return_tensors="pt"
        )
        lab = self.proc.tokenizer.pad(
            [{"input_ids": f["labels"]} for f in features], return_tensors="pt"
        )
        labels = lab["input_ids"].masked_fill(lab.attention_mask.ne(1), -100)
        if (labels[:, 0] == self.proc.tokenizer.bos_token_id).all().cpu().item():
            labels = labels[:, 1:]
        batch["labels"] = labels
        return batch

train_ds = BalancedAccentWhisperDS(train_raw_items, aug_modes, noise_bank, augment=True, seed=SEED)
val_ds = BalancedAccentWhisperDS(val_items, None, noise_bank, augment=False, seed=0)

def compute_metrics_val(pred):
    p_ids = pred.predictions
    if isinstance(p_ids, tuple):
        p_ids = p_ids[0]
    l_ids = pred.label_ids.copy()
    l_ids[l_ids == -100] = tok_w.pad_token_id
    ps = tok_w.batch_decode(p_ids, skip_special_tokens=True)
    ls = tok_w.batch_decode(l_ids, skip_special_tokens=True)
    pairs = [(norm_asr_text(r), norm_asr_text(h)) for r, h in zip(ls, ps) if norm_asr_text(r)]
    return {"wer": float(jiwer.wer([p[0] for p in pairs], [p[1] for p in pairs])) if pairs else 1.0}

# Conservative LR prevents catastrophic forgetting of clean English
train_bs = 16 if (VRAM_GB >= 20 and WHISPER_TAG == "base.en") else 8
grad_accum = max(1, 32 // train_bs)
eff_bs = train_bs * grad_accum
num_epochs = 4
steps_per_epoch = max(1, math.ceil(len(train_ds) / eff_bs))
max_steps = min(SCALE_CFG["max_steps"], steps_per_epoch * num_epochs)
eval_steps = max(50, min(200 if RESOLVED_SCALE != "standard" else 100, steps_per_epoch // 2 if steps_per_epoch >= 100 else steps_per_epoch))
warmup_steps = max(10, int(max_steps * 0.10))
lr = 1e-4 if USE_LORA else (5e-6 if WHISPER_TAG == "small.en" else 8e-6)
ckpt_dir = (DRIVE_CKPT_ROOT / RUN_TAG) if DRIVE_CKPT_ROOT is not None else (WORK / "ckpt_whisper_accent")
ckpt_dir.mkdir(parents=True, exist_ok=True)

print(
    f"Training plan -> scale={RESOLVED_SCALE} | model={WHISPER_ID} | lora={USE_LORA} | bs={train_bs}x{grad_accum}={eff_bs} | "
    f"lr={lr} | max_steps={max_steps} | eval_steps={eval_steps} | warmup={warmup_steps} | "
    f"label_smoothing={LABEL_SMOOTHING} | fp16={USE_FP16} bf16={USE_BF16} | grad_ckpt={ENABLE_GRAD_CHECKPOINTING} | ckpt_dir={ckpt_dir}"
)

wa_params = inspect.signature(Seq2SeqTrainingArguments.__init__).parameters
w_kw = dict(
    output_dir=str(ckpt_dir),
    per_device_train_batch_size=train_bs,
    gradient_accumulation_steps=grad_accum,
    learning_rate=lr,
    lr_scheduler_type="cosine",
    warmup_steps=warmup_steps,
    weight_decay=0.01,
    max_grad_norm=1.0,
    max_steps=max_steps,
    gradient_checkpointing=ENABLE_GRAD_CHECKPOINTING,
    fp16=USE_FP16,
    bf16=USE_BF16,
    label_smoothing_factor=LABEL_SMOOTHING,
    per_device_eval_batch_size=16,
    predict_with_generate=True,
    generation_max_length=96,
    save_steps=eval_steps,
    eval_steps=eval_steps,
    logging_steps=max(20, eval_steps // 2),
    save_total_limit=2,
    load_best_model_at_end=True,
    metric_for_best_model="wer",
    greater_is_better=False,
    report_to="none",
    remove_unused_columns=False,
    dataloader_num_workers=0,  # safe in Colab with in-memory numpy arrays
    seed=SEED,
)
if "eval_strategy" in wa_params:
    w_kw["eval_strategy"] = "steps"
elif "evaluation_strategy" in wa_params:
    w_kw["evaluation_strategy"] = "steps"

wt_params = inspect.signature(Seq2SeqTrainer.__init__).parameters
wt_kw = dict(
    args=Seq2SeqTrainingArguments(**w_kw),
    model=w_model,
    train_dataset=train_ds,
    eval_dataset=val_ds,
    data_collator=SpeechSeq2SeqCollator(processor),
    compute_metrics=compute_metrics_val,
    callbacks=[EarlyStoppingCallback(early_stopping_patience=3)],
)
if "processing_class" in wt_params:
    wt_kw["processing_class"] = fe_w
else:
    wt_kw["tokenizer"] = fe_w

from transformers.models.whisper.modeling_whisper import shift_tokens_right

class WhisperSeq2SeqTrainer(Seq2SeqTrainer):
    def compute_loss(self, model, inputs, return_outputs=False, **kwargs):
        if (
            self.label_smoother is not None
            and "labels" in inputs
            and "decoder_input_ids" not in inputs
        ):
            cfg = model.module.config if hasattr(model, "module") else model.config
            inputs = dict(inputs)
            inputs["decoder_input_ids"] = shift_tokens_right(
                inputs["labels"],
                cfg.pad_token_id,
                cfg.decoder_start_token_id,
            )
        return super().compute_loss(model, inputs, return_outputs=return_outputs, **kwargs)

trainer = WhisperSeq2SeqTrainer(**wt_kw)
train_result = trainer.train()
print("Training finished:", {k: round(v, 4) if isinstance(v, float) else v for k, v in train_result.metrics.items()})

if USE_LORA:
    w_model = w_model.merge_and_unload()

print(f"Evaluating finetuned HF {WHISPER_ID} on held-out test splits...")
FINETUNED_HF_METRICS = eval_hf_whisper_splits(w_model, EVAL_SPLITS, f"finetuned_hf_{WHISPER_TAG}")

# Keep merged checkpoint on disk cleanly for Cell 6 export
FT_HF_DIR = WORK / "whisper_ft_hf"
FT_HF_DIR.mkdir(parents=True, exist_ok=True)
w_model.save_pretrained(str(FT_HF_DIR))
processor.save_pretrained(str(FT_HF_DIR))
TRAINING_META = {
    "whisper_id": WHISPER_ID,
    "whisper_tag": WHISPER_TAG,
    "use_lora": USE_LORA,
    "lr": lr,
    "eff_bs": eff_bs,
    "max_steps": max_steps,
    "actual_steps": int(trainer.state.global_step),
    "best_metric_val_wer": round(float(trainer.state.best_metric), 4) if trainer.state.best_metric is not None else None,
    "label_smoothing": LABEL_SMOOTHING,
    "precision": "bf16" if USE_BF16 else "fp16",
    "grad_checkpointing": ENABLE_GRAD_CHECKPOINTING,
}
del trainer
if DRIVE_CKPT_ROOT is None and ckpt_dir.exists():
    shutil.rmtree(ckpt_dir, ignore_errors=True)  # free intermediate checkpoints once merged model is saved
gc.collect()
torch.cuda.empty_cache()
print("Saved merged HF checkpoint ->", FT_HF_DIR)
"""


CELL_6_CODE = r"""
# Cell 6: Export finetuned Whisper -> sherpa-onnx INT8, full apples-to-apples eval & automatic promotion gate
import gc
import json
import shutil
import subprocess
import sys
from pathlib import Path
import sherpa_onnx
import torch
import whisper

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

print(f"Converting finetuned HF {WHISPER_ID} -> OpenAI .pt (strict=True)...")
ref_w = whisper.load_model(WHISPER_TAG, device="cpu")
oai_sd = hf_whisper_to_openai_sd(w_model.state_dict(), list(ref_w.state_dict().keys()))
for k in ref_w.state_dict():
    assert tuple(oai_sd[k].shape) == tuple(ref_w.state_dict()[k].shape), f"Shape mismatch on {k}"
custom_pt = WORK / f"whisper_{WHISPER_TAG}_accent_ft.pt"
torch.save({"dims": ref_w.dims.__dict__, "model_state_dict": oai_sd}, str(custom_pt))
del ref_w, w_model, oai_sd
gc.collect()
torch.cuda.empty_cache()

# Verified k2-fsa/sherpa-onnx export script with legacy dynamo=False wrapper
so_dir = Path("/content/sherpa-onnx")
if not (so_dir / "scripts/whisper/export-onnx.py").exists():
    subprocess.check_call(["git", "clone", "--depth", "1", "https://github.com/k2-fsa/sherpa-onnx.git", str(so_dir)])
exp_dir = so_dir / "scripts/whisper"
exp_py = exp_dir / "export-onnx.py"
wrapper_py = WORK / "run_whisper_export.py"
wrapper_py.write_text(
    "\n".join([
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
        f"    if name == '{WHISPER_TAG}':",
        f"        ck = torch.load(r'{custom_pt}', map_location='cpu', weights_only=False)",
        "        m.load_state_dict(ck['model_state_dict'], strict=True)",
        f"        print('Loaded finetuned Whisper {WHISPER_TAG} checkpoint (strict=True)')",
        "    return m",
        "whisper.load_model = _custom_load",
        f"sys.argv = [r'{exp_py}', '--model', '{WHISPER_TAG}']",
        f"runpy.run_path(r'{exp_py}', run_name='__main__')",
    ]) + "\n",
    encoding="utf-8",
)
print(f"Exporting {WHISPER_TAG} INT8 ONNX via k2-fsa/sherpa-onnx/scripts/whisper/export-onnx.py ...")
subprocess.check_call([sys.executable, str(wrapper_py)], cwd=str(exp_dir))

ft_int8_dir = WORK / f"whisper-{WHISPER_TAG}-ft-int8"
if ft_int8_dir.exists():
    shutil.rmtree(ft_int8_dir)
ft_int8_dir.mkdir(parents=True, exist_ok=True)
for suffix in ("encoder.int8.onnx", "decoder.int8.onnx", "tokens.txt"):
    fp = exp_dir / f"{WHISPER_TAG}-{suffix}"
    assert fp.exists() and fp.stat().st_size > 1000, f"Missing or empty exported file: {fp}"
    shutil.copy2(fp, ft_int8_dir / fp.name)

print("\n=== Evaluating Exported Finetuned Whisper INT8 in sherpa-onnx (exact same WAVs) ===")
ft_rec = sherpa_onnx.OfflineRecognizer.from_whisper(
    encoder=str(ft_int8_dir / f"{WHISPER_TAG}-encoder.int8.onnx"),
    decoder=str(ft_int8_dir / f"{WHISPER_TAG}-decoder.int8.onnx"),
    tokens=str(ft_int8_dir / f"{WHISPER_TAG}-tokens.txt"),
    language="en",
    task="transcribe",
    num_threads=BENCH_THREADS,
    provider="cpu",
)
FT_INT8_LABEL = f"whisper-{WHISPER_TAG}-ft-int8"
FT_INT8_METRICS = eval_sherpa_recognizer(ft_rec, FT_INT8_LABEL, ft_int8_dir, "whisper_int8_finetuned")
del ft_rec

# --- Apples-to-apples Promotion Gate ---
# Gate rule:
#   1) Finetuned INT8 real-accent WER MUST improve vs matching stock Whisper baseline.
#   2) Finetuned INT8 clean WER regression MUST be <= +0.5 percentage points (+0.005).
#   Otherwise keep the BEST baseline from Cell 4 and clearly explain why.
matching_stock_key = f"whisper-{WHISPER_TAG}-int8"
if matching_stock_key in BASE_CACHE:
    ref_source = matching_stock_key
    ref_clean_wer = BASE_CACHE[matching_stock_key]["metrics"]["splits"]["test_clean"]["wer"]
    ref_accent_wer = BASE_CACHE[matching_stock_key]["metrics"]["splits"]["test_accent_real"]["wer"]
else:
    ref_source = f"stock_hf_{WHISPER_TAG} (fallback — INT8 baseline missing)"
    ref_clean_wer = STOCK_HF_METRICS["test_clean"]["wer"]
    ref_accent_wer = STOCK_HF_METRICS["test_accent_real"]["wer"]

ft_clean_wer = FT_INT8_METRICS["splits"]["test_clean"]["wer"]
ft_accent_wer = FT_INT8_METRICS["splits"]["test_accent_real"]["wer"]
clean_delta = ft_clean_wer - ref_clean_wer
accent_delta = ft_accent_wer - ref_accent_wer

accent_improved = ft_accent_wer < ref_accent_wer
clean_ok = clean_delta <= PROMOTION_MAX_CLEAN_REGRESSION
ft_passes_gate = accent_improved and clean_ok

def _rank_baseline(item):
    _k, val = item
    sp = val["metrics"]["splits"]
    return (sp["test_accent_real"]["wer"], sp["test_clean"]["wer"], sp["overall"]["mean_ms"])

best_base_key = min(BASE_CACHE.items(), key=_rank_baseline)[0] if BASE_CACHE else None

reasons = []
if ft_passes_gate:
    SELECTED_ASR_KEY = FT_INT8_LABEL
    SELECTED_ASR_DIR = ft_int8_dir
    SELECTED_ASR_METRICS = FT_INT8_METRICS
    reasons.append(
        f"PROMOTED {FT_INT8_LABEL}: real-accent WER improved by {-accent_delta*100:.2f} pp "
        f"({ref_accent_wer*100:.2f}% -> {ft_accent_wer*100:.2f}%) vs {ref_source}, "
        f"and clean WER delta was {clean_delta*100:+.2f} pp (<= +{PROMOTION_MAX_CLEAN_REGRESSION*100:.1f} pp limit)."
    )
    if "moonshine-base-en-quantized" in BASE_CACHE:
        mb = BASE_CACHE["moonshine-base-en-quantized"]["metrics"]["splits"]
        ft_ms = FT_INT8_METRICS["splits"]["overall"]["mean_ms"]
        mb_ms = mb["overall"]["mean_ms"]
        if mb_ms < ft_ms:
            reasons.append(
                f"Latency note: moonshine-base-en-quantized is faster ({mb_ms:.1f} ms vs {ft_ms:.1f} ms mean; "
                f"accent WER {mb['test_accent_real']['wer']*100:.2f}% vs {ft_accent_wer*100:.2f}%). "
                "Keep Moonshine available if low-latency mode is preferred on phone."
            )
else:
    if not accent_improved:
        reasons.append(
            f"Real-accent WER did NOT improve vs {ref_source} "
            f"({ref_accent_wer*100:.2f}% -> {ft_accent_wer*100:.2f}%, delta {accent_delta*100:+.2f} pp)."
        )
    if not clean_ok:
        reasons.append(
            f"Clean WER regressed beyond +{PROMOTION_MAX_CLEAN_REGRESSION*100:.1f} pp limit vs {ref_source} "
            f"({ref_clean_wer*100:.2f}% -> {ft_clean_wer*100:.2f}%, delta {clean_delta*100:+.2f} pp)."
        )
    if best_base_key is not None:
        SELECTED_ASR_KEY = best_base_key
        SELECTED_ASR_DIR = BASE_CACHE[best_base_key]["dir"]
        SELECTED_ASR_METRICS = BASE_CACHE[best_base_key]["metrics"]
        reasons.append(f"REJECTED finetuned INT8 -> keeping best baseline: {best_base_key}.")
    else:
        SELECTED_ASR_KEY = FT_INT8_LABEL
        SELECTED_ASR_DIR = ft_int8_dir
        SELECTED_ASR_METRICS = FT_INT8_METRICS
        reasons.append("No Cell 4 baseline completed; retaining finetuned Whisper INT8 with warning.")

asr_winner_out = OUT / "asr_winner"
if asr_winner_out.exists():
    shutil.rmtree(asr_winner_out)
shutil.copytree(SELECTED_ASR_DIR, asr_winner_out)
(asr_winner_out / "model_meta.json").write_text(
    json.dumps({
        "selected_model": SELECTED_ASR_KEY,
        "kind": SELECTED_ASR_METRICS["kind"],
        "promoted_finetuned": bool(ft_passes_gate),
        "metrics": SELECTED_ASR_METRICS,
        "files": sorted(p.name for p in asr_winner_out.iterdir() if p.is_file()),
    }, indent=2),
    encoding="utf-8",
)

EVAL_ACCENT_ASR = {
    "hardware": {
        "gpu": GPU_NAME,
        "compute_cap": f"sm_{MAJOR_CC}{MINOR_CC}",
        "vram_gb": round(VRAM_GB, 2),
        "cpu_cores": CPU_CORES,
        "bench_threads": BENCH_THREADS,
        "precision": "bf16" if USE_BF16 else "fp16",
    },
    "dataset_summary": DATASET_SUMMARY,
    "training_meta": TRAINING_META,
    "hf_eval": {
        "stock_hf": STOCK_HF_METRICS,
        "finetuned_hf": FINETUNED_HF_METRICS,
    },
    "sherpa_onnx_baselines": {k: v["metrics"] for k, v in BASE_CACHE.items()},
    "sherpa_onnx_finetuned_int8": FT_INT8_METRICS,
    "promotion_gate": {
        "reference_model": ref_source,
        "accent_wer_delta_pp": round(accent_delta * 100, 2),
        "clean_wer_delta_pp": round(clean_delta * 100, 2),
        "max_allowed_clean_regression_pp": round(PROMOTION_MAX_CLEAN_REGRESSION * 100, 2),
        "accent_improved": bool(accent_improved),
        "clean_regression_ok": bool(clean_ok),
        "finetuned_promoted": bool(ft_passes_gate),
        "selected_model": SELECTED_ASR_KEY,
        "explanation": " ".join(reasons),
    },
}
(OUT / "eval_accent_asr.json").write_text(json.dumps(EVAL_ACCENT_ASR, indent=2), encoding="utf-8")

print("\n=== FULL APPLES-TO-APPLES ASR SUMMARY (sherpa-onnx CPU) ===")
all_rows = [v["metrics"] for v in BASE_CACHE.values()] + [FT_INT8_METRICS]
for row in all_rows:
    sp = row["splits"]
    mark = " <-- WINNER" if row["model"] == SELECTED_ASR_KEY else ""
    print(
        f"  {row['model']:28s} | clean={sp['test_clean']['wer']*100:5.2f}% | "
        f"accent={sp['test_accent_real']['wer']*100:5.2f}% | "
        f"noisy={sp['test_noisy']['wer']*100:5.2f}% | "
        f"mean={sp['overall']['mean_ms']:6.1f}ms | RTF={sp['overall']['rtf_cpu']:.3f}{mark}"
    )
print("\nPROMOTION GATE DECISION:", EVAL_ACCENT_ASR["promotion_gate"]["explanation"])
"""


CELL_7_CODE = r"""
# Cell 7: Most-Natural Fast Offline English Neural TTS Benchmark (NO piper_tts.train!)
# All URLs HTTP-200 verified against k2-fsa/sherpa-onnx releases:
#   - Tier 3 (highest prosody): Matcha-TTS (matcha-icefall-en_US-ljspeech + vocos-22khz-univ),
#                               Kokoro v1.0 INT8 reference (af_heart, sid=3; skipped from pack if rtf>0.60 unless FORCE_KOKORO_TTS=True)
#   - Tier 2 (high-clarity neural): Piper -high (ryan-high, lessac-high, cori-high),
#                                   KittenTTS (kitten-mini-en-v0_1-fp16, kitten-nano-en-v0_2-fp16)
#   - Tier 1 (fast reliable): Piper -medium (libritts_r-medium, hfc_female-medium, alba-medium, amy-medium)
# Renders inline audio players for every voice, validates 5 NORYX replies (>0.5s & non-silent RMS),
# filters fast neural voices with rtf_cpu < TTS_MAX_RTF_CPU (0.45), and ranks by naturalness tier
# first and fastest rtf_cpu as tie-breaker.
import json
import shutil
import tarfile
import time
import urllib.request
from pathlib import Path
import numpy as np
import sherpa_onnx
import soundfile as sf
from IPython.display import Audio as IPAudio, display

TTS_WORK = WORK / "tts_candidates"
TTS_SAMPLES = OUT / "tts_samples"
TTS_WINNER_OUT = OUT / "tts_winner"
for d in (TTS_WORK, TTS_SAMPLES):
    d.mkdir(parents=True, exist_ok=True)

VOCOS_URL = "https://github.com/k2-fsa/sherpa-onnx/releases/download/vocoder-models/vocos-22khz-univ.onnx"
SHARED_ESPEAK_TAR = TTS_WORK / "espeak-ng-data.tar.bz2"
SHARED_ESPEAK_DIR = TTS_WORK / "shared_espeak"

# (name, kind, naturalness_tier, url, sid, approx_archive_mib)
TTS_CANDIDATES = [
    ("matcha-icefall-en_US-ljspeech", "matcha", 3, "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/matcha-icefall-en_US-ljspeech.tar.bz2", 0, 73.2),
    ("en_US-lessac-high", "vits_piper", 2, "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-en_US-lessac-high.tar.bz2", 0, 110.2),
    ("en_US-ryan-high", "vits_piper", 2, "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-en_US-ryan-high.tar.bz2", 0, 110.3),
    ("en_GB-cori-high", "vits_piper", 2, "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-en_GB-cori-high.tar.bz2", 0, 110.2),
    ("kitten-mini-en-v0_1-fp16", "kitten", 2, "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kitten-mini-en-v0_1-fp16.tar.bz2", 0, 149.4),
    ("kitten-nano-en-v0_2-fp16", "kitten", 2, "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kitten-nano-en-v0_2-fp16.tar.bz2", 0, 25.4),
    ("en_US-libritts_r-medium", "vits_piper", 1, "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-en_US-libritts_r-medium.tar.bz2", 0, 78.2),
    ("en_US-hfc_female-medium", "vits_piper", 1, "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-en_US-hfc_female-medium.tar.bz2", 0, 64.1),
    ("en_GB-alba-medium", "vits_piper", 1, "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-en_GB-alba-medium.tar.bz2", 0, 64.1),
    ("en_US-amy-medium", "vits_piper", 1, "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-en_US-amy-medium.tar.bz2", 0, 64.1),
    ("kokoro-v1_0-int8-af_heart", "kokoro_ref", 3, "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kokoro-int8-multi-lang-v1_0.tar.bz2", 3, 126.2),
]

NORYX_REPLIES = [
    "Done. Your alarm is set for seven thirty tomorrow morning.",
    "I found two reminders for today: submit the project notes at four PM and call home tonight.",
    "Right now I am running completely offline, so your voice clips stay privately on your phone.",
    "Your battery is at sixty eight percent, which should easily last through the next five hours.",
    "Sure thing. I saved that note under your work list and I will remind you before your meeting.",
]

def _ensure_shared_espeak() -> Path:
    if not SHARED_ESPEAK_TAR.exists():
        urllib.request.urlretrieve(
            "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/espeak-ng-data.tar.bz2",
            SHARED_ESPEAK_TAR,
        )
    if not SHARED_ESPEAK_DIR.exists():
        SHARED_ESPEAK_DIR.mkdir(parents=True, exist_ok=True)
        with tarfile.open(SHARED_ESPEAK_TAR, "r:bz2") as tf:
            tf.extractall(SHARED_ESPEAK_DIR)
    return next(p for p in SHARED_ESPEAK_DIR.rglob("espeak-ng-data") if p.is_dir())

def _ensure_vocos() -> Path:
    vp = TTS_WORK / "vocos-22khz-univ.onnx"
    if not vp.exists():
        print("Downloading vocos-22khz-univ.onnx (51.4 MiB)...")
        urllib.request.urlretrieve(VOCOS_URL, vp)
    return vp

def _download_extract(name: str, url: str) -> Path:
    tar_p = TTS_WORK / f"{name}.tar.bz2"
    ext_d = TTS_WORK / name
    if not tar_p.exists():
        print(f"Downloading {name}...")
        urllib.request.urlretrieve(url, tar_p)
    if not ext_d.exists():
        ext_d.mkdir(parents=True, exist_ok=True)
        with tarfile.open(tar_p, "r:bz2") as tf:
            tf.extractall(ext_d)
    tar_p.unlink(missing_ok=True)
    return ext_d

def _build_tts_engine(kind: str, ext_d: Path):
    espeak_d = next((p for p in ext_d.rglob("espeak-ng-data") if p.is_dir()), None) or _ensure_shared_espeak()
    tokens_f = next(ext_d.rglob("tokens.txt"), None)
    if tokens_f is None:
        raise FileNotFoundError(f"No tokens.txt found in {ext_d}")

    if kind == "matcha":
        acoustic_f = next(iter(sorted(ext_d.rglob("model-steps-*.onnx"))), None) or next(iter(sorted(ext_d.rglob("*.onnx"))), None)
        if acoustic_f is None:
            raise FileNotFoundError(f"No Matcha acoustic ONNX in {ext_d}")
        vocoder_f = _ensure_vocos()
        lex_f = next(iter(list(ext_d.rglob("lexicon.txt")) + list(ext_d.rglob("*lexicon*en*.txt"))), None)
        m_cfg = sherpa_onnx.OfflineTtsModelConfig(
            matcha=sherpa_onnx.OfflineTtsMatchaModelConfig(
                acoustic_model=str(acoustic_f),
                vocoder=str(vocoder_f),
                tokens=str(tokens_f),
                data_dir=str(espeak_d),
                lexicon=str(lex_f) if lex_f else "",
            ),
            num_threads=BENCH_THREADS,
            provider="cpu",
        )
        assets = {"acoustic": acoustic_f, "vocoder": vocoder_f, "tokens": tokens_f, "lexicon": lex_f, "espeak": espeak_d}
    elif kind == "kitten":
        if not hasattr(sherpa_onnx, "OfflineTtsKittenModelConfig"):
            raise RuntimeError("Installed sherpa-onnx lacks OfflineTtsKittenModelConfig")
        model_f = next(iter(sorted(ext_d.rglob("*.onnx"))), None)
        voices_f = next(ext_d.rglob("voices.bin"), None)
        if not (model_f and voices_f):
            raise FileNotFoundError(f"Missing Kitten ONNX or voices.bin in {ext_d}")
        m_cfg = sherpa_onnx.OfflineTtsModelConfig(
            kitten=sherpa_onnx.OfflineTtsKittenModelConfig(
                model=str(model_f),
                voices=str(voices_f),
                tokens=str(tokens_f),
                data_dir=str(espeak_d),
            ),
            num_threads=BENCH_THREADS,
            provider="cpu",
        )
        assets = {"model": model_f, "voices": voices_f, "tokens": tokens_f, "espeak": espeak_d}
    elif kind == "kokoro_ref":
        model_f = next(ext_d.rglob("model.int8.onnx"), None) or next(iter(sorted(ext_d.rglob("*.onnx"))), None)
        voices_f = next(ext_d.rglob("voices.bin"), None)
        lex_us = next(iter(list(ext_d.rglob("lexicon-us-en.txt")) + list(ext_d.rglob("lexicon-en-us.txt"))), None)
        lex_gb = next(ext_d.rglob("lexicon-gb-en.txt"), None)
        if not (model_f and voices_f):
            raise FileNotFoundError(f"Missing Kokoro ONNX or voices.bin in {ext_d}")
        m_cfg = sherpa_onnx.OfflineTtsModelConfig(
            kokoro=sherpa_onnx.OfflineTtsKokoroModelConfig(
                model=str(model_f),
                voices=str(voices_f),
                tokens=str(tokens_f),
                data_dir=str(espeak_d),
                lexicon=str(lex_us) if lex_us else "",
            ),
            num_threads=BENCH_THREADS,
            provider="cpu",
        )
        assets = {"model": model_f, "voices": voices_f, "tokens": tokens_f, "lexicon_us": lex_us, "lexicon_gb": lex_gb, "espeak": espeak_d}
    else:
        model_f = next(iter(sorted(ext_d.rglob("*.onnx"))), None)
        if model_f is None:
            raise FileNotFoundError(f"No VITS Piper ONNX found in {ext_d}")
        cfg_f = next(ext_d.rglob("*.onnx.json"), None)
        m_cfg = sherpa_onnx.OfflineTtsModelConfig(
            vits=sherpa_onnx.OfflineTtsVitsModelConfig(
                model=str(model_f),
                tokens=str(tokens_f),
                data_dir=str(espeak_d),
            ),
            num_threads=BENCH_THREADS,
            provider="cpu",
        )
        assets = {"model": model_f, "tokens": tokens_f, "cfg": cfg_f, "espeak": espeak_d}

    tts = sherpa_onnx.OfflineTts(sherpa_onnx.OfflineTtsConfig(model=m_cfg))
    return tts, assets

def _assets_size_mib(assets: dict) -> float:
    total = 0
    for k, val in assets.items():
        if val is None:
            continue
        if k == "espeak":
            total += sum(p.stat().st_size for p in val.rglob("*") if p.is_file())
        elif val.exists():
            total += val.stat().st_size
    return round(total / (1024 * 1024), 2)

tts_results = []
tts_assets_map = {}

print(f"=== Benchmarking {len(TTS_CANDIDATES)} Natural Neural English TTS Voices (threads={BENCH_THREADS}) ===")
print(f"Target fast filter: rtf_cpu < {TTS_MAX_RTF_CPU} | FORCE_KOKORO_TTS={FORCE_KOKORO_TTS}\n")

for voice_name, kind, tier, url, sid, _est_mb in TTS_CANDIDATES:
    try:
        ext_d = _download_extract(voice_name, url)
        tts, assets = _build_tts_engine(kind, ext_d)
        # Warmup once so ORT arena setup does not skew first reply latency
        _ = tts.generate("Ready.", sid=sid, speed=1.0)

        utter_stats = []
        tot_synth, tot_audio = 0.0, 0.0
        all_ok = True
        sp_wav = TTS_SAMPLES / f"{voice_name}_sample.wav"
        for i, text in enumerate(NORYX_REPLIES):
            t0 = time.perf_counter()
            aud = tts.generate(text, sid=sid, speed=1.0)
            synth_s = time.perf_counter() - t0
            samples = np.asarray(aud.samples, dtype=np.float32)
            sr = int(aud.sample_rate)
            audio_s = float(len(samples) / max(sr, 1))
            rms = float(np.sqrt(np.mean(samples ** 2))) if samples.size else 0.0
            if audio_s <= 0.5 or rms < 1e-4:
                all_ok = False
            tot_synth += synth_s
            tot_audio += audio_s
            utter_stats.append({
                "idx": i,
                "synth_sec": round(synth_s, 3),
                "audio_sec": round(audio_s, 3),
                "rtf_cpu": round(synth_s / max(audio_s, 1e-6), 4),
                "rms": round(rms, 5),
            })
            if i == 0:
                sf.write(str(sp_wav), samples, sr)

        rtf_mean = tot_synth / max(tot_audio, 1e-6)
        pack_mib = _assets_size_mib(assets)
        skip_pack_reason = ""
        if kind == "kokoro_ref" and rtf_mean > 0.60 and not FORCE_KOKORO_TTS:
            skip_pack_reason = f"Kokoro reference rtf_cpu={rtf_mean:.2f} > 0.60 (set FORCE_KOKORO_TTS=True to force-pack)"

        rec = {
            "voice": voice_name,
            "kind": kind,
            "naturalness_tier": tier,
            "sid": sid,
            "num_speakers": int(getattr(tts, "num_speakers", 1)),
            "sample_rate": int(getattr(tts, "sample_rate", 22050)),
            "total_synth_sec": round(tot_synth, 3),
            "total_audio_sec": round(tot_audio, 3),
            "mean_synth_sec": round(tot_synth / len(NORYX_REPLIES), 3),
            "mean_audio_sec": round(tot_audio / len(NORYX_REPLIES), 3),
            "min_audio_sec": round(min(u["audio_sec"] for u in utter_stats), 3),
            "rtf_cpu": round(rtf_mean, 4),
            "meets_rtf_target": bool(rtf_mean < TTS_MAX_RTF_CPU),
            "all_wavs_valid_gt_0_5s": bool(all_ok),
            "eligible_to_pack": bool(all_ok and not skip_pack_reason),
            "skip_pack_reason": skip_pack_reason,
            "size_mib": pack_mib,
            "utterances": utter_stats,
        }
        tts_results.append(rec)
        tts_assets_map[voice_name] = assets
        note = f" [REF ONLY: {skip_pack_reason}]" if skip_pack_reason else ""
        print(
            f"  [T{tier} | {voice_name:29s}] RTF={rec['rtf_cpu']:.4f} | "
            f"synth={rec['total_synth_sec']:5.2f}s / audio={rec['total_audio_sec']:5.2f}s | "
            f"size={pack_mib:5.1f}MiB | valid={rec['all_wavs_valid_gt_0_5s']}{note}"
        )
        display(IPAudio(str(sp_wav)))
        del tts
    except Exception as exc:
        print(f"  WARN: TTS voice {voice_name} ({kind}) failed: {str(exc)[:180]}")

valid_packable = [r for r in tts_results if r["eligible_to_pack"]]
if not valid_packable:
    valid_any = [r for r in tts_results if r["all_wavs_valid_gt_0_5s"]]
    if not valid_any:
        raise RuntimeError("No valid neural EN TTS voice passed the >0.5s audio sanity check!")
    valid_packable = valid_any

fast_packable = [r for r in valid_packable if r["rtf_cpu"] < TTS_MAX_RTF_CPU]
if FORCE_KOKORO_TTS and any(r["kind"] == "kokoro_ref" and r["all_wavs_valid_gt_0_5s"] for r in tts_results):
    TTS_WINNER = next(r for r in tts_results if r["kind"] == "kokoro_ref" and r["all_wavs_valid_gt_0_5s"])
    tts_reason = f"FORCE_KOKORO_TTS=True: packed Kokoro v1.0 INT8 af_heart (rtf_cpu={TTS_WINNER['rtf_cpu']:.4f}, size={TTS_WINNER['size_mib']:.1f} MiB)."
elif fast_packable:
    # Rank by naturalness tier DESC (Matcha/Kokoro T3 > Piper-high/Kitten T2 > Piper-medium T1), then fastest rtf_cpu ASC
    TTS_WINNER = min(fast_packable, key=lambda r: (-r["naturalness_tier"], r["rtf_cpu"], r["size_mib"]))
    tts_reason = (
        f"Selected T{TTS_WINNER['naturalness_tier']} {TTS_WINNER['voice']} ({TTS_WINNER['kind']}, "
        f"rtf_cpu={TTS_WINNER['rtf_cpu']:.4f} < {TTS_MAX_RTF_CPU}, size={TTS_WINNER['size_mib']:.1f} MiB, all 5 WAVs > 0.5s). "
        "Listen to the inline audio players above to compare prosody against Kokoro v1.0 af_heart."
    )
else:
    TTS_WINNER = min(valid_packable, key=lambda r: (r["rtf_cpu"], -r["naturalness_tier"], r["size_mib"]))
    tts_reason = (
        f"WARN: No eligible voice met rtf_cpu < {TTS_MAX_RTF_CPU} on this CPU; selected fastest valid voice "
        f"{TTS_WINNER['voice']} (T{TTS_WINNER['naturalness_tier']}, rtf_cpu={TTS_WINNER['rtf_cpu']:.4f}, size={TTS_WINNER['size_mib']:.1f} MiB)."
    )

# Stage winning TTS cleanly
if TTS_WINNER_OUT.exists():
    shutil.rmtree(TTS_WINNER_OUT)
TTS_WINNER_OUT.mkdir(parents=True, exist_ok=True)
winfo = tts_assets_map[TTS_WINNER["voice"]]
copied_files = {}
for key, val in winfo.items():
    if val is None:
        continue
    if key == "espeak":
        shutil.copytree(val, TTS_WINNER_OUT / "espeak-ng-data")
        copied_files["data_dir"] = "espeak-ng-data"
    else:
        shutil.copy2(val, TTS_WINNER_OUT / val.name)
        copied_files[key] = val.name
(TTS_WINNER_OUT / "model_meta.json").write_text(
    json.dumps({
        "voice": TTS_WINNER["voice"],
        "kind": TTS_WINNER["kind"],
        "naturalness_tier": TTS_WINNER["naturalness_tier"],
        "sid": TTS_WINNER["sid"],
        "sample_rate": TTS_WINNER["sample_rate"],
        "rtf_cpu": TTS_WINNER["rtf_cpu"],
        "files": copied_files,
    }, indent=2),
    encoding="utf-8",
)

EVAL_FAST_TTS = {
    "previous_kokoro_v1_int8_ref_rtf_cpu": "3.63-6.20",
    "target_rtf_cpu": TTS_MAX_RTF_CPU,
    "force_kokoro_tts": bool(FORCE_KOKORO_TTS),
    "bench_threads": BENCH_THREADS,
    "sentences": NORYX_REPLIES,
    "results": tts_results,
    "winner": TTS_WINNER,
    "selection_reason": tts_reason,
}
(OUT / "eval_fast_tts.json").write_text(json.dumps(EVAL_FAST_TTS, indent=2), encoding="utf-8")

print("\n=== NATURAL NEURAL TTS LEADERBOARD (tier desc, rtf asc) ===")
for r in sorted(tts_results, key=lambda x: (-x["naturalness_tier"], x["rtf_cpu"])):
    mark = " <-- WINNER" if r["voice"] == TTS_WINNER["voice"] else ""
    print(f"  T{r['naturalness_tier']} | {r['voice']:29s} | {r['kind']:10s} | RTF={r['rtf_cpu']:.4f} | size={r['size_mib']:5.1f}MiB | pack={r['eligible_to_pack']}{mark}")

# Clean temporary TTS candidate downloads & tarballs after staging winner
shutil.rmtree(TTS_WORK, ignore_errors=True)
print(f"\nCleaned TTS download cache; free disk on /content: {shutil.disk_usage('/content').free / (1024**3):.1f} GB")
print("FAST TTS DECISION:", tts_reason)
"""


CELL_8_CODE = r"""
# Cell 8: Package winning INT8 ASR + winning fast Piper EN TTS + eval JSONs + SHA256SUMS.txt
# Outputs uniquely named /content/noryx_accent_fast_voice_models.zip and triggers download.
import hashlib
import json
import zipfile
from pathlib import Path

for required in (
    OUT / "asr_winner",
    OUT / "tts_winner",
    OUT / "eval_accent_asr.json",
    OUT / "eval_fast_tts.json",
):
    assert required.exists(), f"Missing required artifact: {required}"

manifest = {
    "bundle_name": "noryx_accent_fast_voice_models",
    "run_tag": RUN_TAG,
    "asr_winner": SELECTED_ASR_KEY,
    "asr_finetuned_promoted": bool(EVAL_ACCENT_ASR["promotion_gate"]["finetuned_promoted"]),
    "tts_winner": TTS_WINNER["voice"],
    "tts_rtf_cpu": TTS_WINNER["rtf_cpu"],
    "hardware": EVAL_ACCENT_ASR["hardware"],
    "user_clips_uploaded": bool(user_upload_info.get("uploaded")),
}
(OUT / "PACKAGE_MANIFEST.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")

def sha256_of(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

all_files = sorted(p for p in OUT.rglob("*") if p.is_file() and p.name != "SHA256SUMS.txt")
sha_lines = [
    f"{sha256_of(p)}  {p.relative_to(OUT).as_posix()}  ({p.stat().st_size} bytes)"
    for p in all_files
]
sha_path = OUT / "SHA256SUMS.txt"
sha_path.write_text("\n".join(sha_lines) + "\n", encoding="utf-8")

zip_path = Path("/content/noryx_accent_fast_voice_models.zip")
if zip_path.exists():
    zip_path.unlink()

pack_files = sorted(p for p in OUT.rglob("*") if p.is_file())
with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=1) as zf:
    for p in pack_files:
        zf.write(p, arcname=p.relative_to(OUT).as_posix())

# Verify archive integrity before download
with zipfile.ZipFile(zip_path, "r") as zf:
    bad = zf.testzip()
    assert bad is None, f"Corrupt zip entry detected: {bad}"

print(f"Created {zip_path} ({zip_path.stat().st_size / (1024*1024):.1f} MiB, {len(pack_files)} files)")
print("Package summary:", json.dumps(manifest, indent=2))
print("\nKey checksums:")
for ln in sha_lines:
    if any(tag in ln for tag in (".onnx", ".ort", "eval_accent_asr.json", "eval_fast_tts.json", "PACKAGE_MANIFEST.json")):
        print(" ", ln)

try:
    from google.colab import files
    files.download(str(zip_path))
except Exception as exc:
    print(f"\nAuto-download unavailable ({exc}). Right-click {zip_path} in the Colab Files sidebar -> Download.")
"""


def build_notebook() -> dict:
    cells = [
        md(TITLE_MD),
        code(CELL_1_CODE),
        code(CELL_2_CODE),
        code(CELL_3_CODE),
        code(CELL_4_CODE),
        code(CELL_5_CODE),
        code(CELL_6_CODE),
        code(CELL_7_CODE),
        code(CELL_8_CODE),
    ]
    return {
        "cells": cells,
        "metadata": {
            "kernelspec": {
                "display_name": "Python 3",
                "language": "python",
                "name": "python3",
            },
            "language_info": {
                "name": "python",
                "version": "3.11",
            },
            "accelerator": "GPU",
        },
        "nbformat": 4,
        "nbformat_minor": 5,
    }


def main() -> None:
    out_path = Path(__file__).resolve().parent / "noryx_accent_voice_colab.ipynb"
    nb = build_notebook()
    out_path.write_text(json.dumps(nb, indent=2, ensure_ascii=False), encoding="utf-8")
    code_count = sum(1 for c in nb["cells"] if c["cell_type"] == "code")
    print(f"Wrote {out_path} ({out_path.stat().st_size} bytes, {len(nb['cells'])} cells, {code_count} code cells)")


if __name__ == "__main__":
    main()
