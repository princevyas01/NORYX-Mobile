import 'noryx_state.dart';

/// How a catalog entry is delivered and laid out inside app-private storage.
enum ModelPackageFormat {
  /// Single `.gguf` file stored in `models/llm/`.
  gguf,

  /// Single `.onnx` file stored in `models/<role>/` (atomic replace for speaker).
  singleFile,

  /// `.tar.bz2` archive containing a 5-file Zipformer2 KWS pack extracted into
  /// `models/kws/active/` and validated by `KwsModelPack.inspect()`.
  tarBz2KwsPack,

  /// `.tar.bz2` archive for `asr` or `tts` extracted into `models/<role>/<id>/`
  /// with strict zip-slip/size/symlink guards and optional file filtering.
  tarBz2RolePack,
}

/// Verified direct-download GGUF catalog for explicit user-initiated downloads.
///
/// SECURITY BOUNDARY:
/// - Nothing in this catalog is ever downloaded automatically or in the background.
/// - Downloads require an explicit user tap over HTTPS only (redirects must stay HTTPS).
/// - Downloaded models generate text locally ONLY. They cannot place calls,
///   launch apps, send SMS/emails, read contacts, or bypass Android permissions
///   or BiometricPrompt confirmation gates.
class RecommendedGgufModel {
  const RecommendedGgufModel({
    required this.id,
    required this.name,
    required this.fileName,
    required this.downloadUrl,
    this.fallbackUrls = const [],
    required this.approxSizeBytes,
    required this.estimatedPeakRamBytes,
    required this.license,
    required this.languages,
    required this.summary,
  });

  final String id;
  final String name;
  final String fileName;
  final String downloadUrl;

  /// Verified HTTPS mirrors hosting the same official model weights.
  final List<String> fallbackUrls;
  final int approxSizeBytes;
  final int estimatedPeakRamBytes;
  final String license;
  final String languages;
  final String summary;

  List<String> get allUrls => [downloadUrl, ...fallbackUrls];

  /// Computes a transparent hardware-fit badge against the live Android RAM
  /// snapshot using the same conservative 20% (min 1.25 GiB) system reserve
  /// enforced by `LocalRuntimePolicy`.
  String fitLabel({required int totalRamBytes, required int availableRamBytes}) {
    if (totalRamBytes <= 0) return 'Check RAM';
    const minReserve = 1280 * 1024 * 1024;
    final twentyPct = (totalRamBytes * 0.20).ceil();
    final reserve = twentyPct > minReserve ? twentyPct : minReserve;
    final usable = availableRamBytes > 0 ? availableRamBytes - reserve : 0;
    final peakGiB = (estimatedPeakRamBytes / (1024 * 1024 * 1024)).toStringAsFixed(1);
    final totalGiB = totalRamBytes / (1024 * 1024 * 1024);

    if (availableRamBytes > 0 && estimatedPeakRamBytes > usable) {
      final needFreeGiB =
          ((estimatedPeakRamBytes + reserve) / (1024 * 1024 * 1024)).toStringAsFixed(1);
      return 'Needs ~$needFreeGiB GiB free RAM (close apps first)';
    }
    if (estimatedPeakRamBytes <= 1200 * 1024 * 1024 && totalGiB >= 4.0) {
      return 'Ultra-light · Ready now (~$peakGiB GiB peak)';
    }
    if (estimatedPeakRamBytes <= 2200 * 1024 * 1024 && totalGiB >= 6.0) {
      return 'Best quality fit (~$peakGiB GiB peak)';
    }
    if (estimatedPeakRamBytes <= 3400 * 1024 * 1024 && totalGiB >= 8.0) {
      return 'High quality (~$peakGiB GiB peak)';
    }
    return 'May exceed RAM reserve (~$peakGiB GiB peak)';
  }
}

/// Verified catalog entry for non-LLM model roles (`kws`, `vad`, `asr`, `tts`, `speaker`).
///
/// Every URL, byte size, and SHA-256 digest below was verified directly against
/// official `k2-fsa/sherpa-onnx` GitHub release metadata and `checksum.txt`.
class ModelCatalogEntry {
  const ModelCatalogEntry({
    required this.id,
    required this.role,
    required this.name,
    required this.fileName,
    required this.format,
    required this.downloadUrl,
    this.fallbackUrls = const [],
    required this.approxSizeBytes,
    this.expectedSha256,
    required this.license,
    required this.languages,
    required this.summary,
    this.extractFileNames = const [],
    this.extractIncludeDirs = const [],
    this.maxExtractedBytes = 256 * 1024 * 1024,
  });

  final String id;
  final ModelRole role;
  final String name;

  /// Canonical leaf filename on disk for single-file roles, or archive filename.
  final String fileName;
  final ModelPackageFormat format;
  final String downloadUrl;
  final List<String> fallbackUrls;
  final int approxSizeBytes;

  /// Optional lowercase hex SHA-256 verified before committing/extracting.
  final String? expectedSha256;
  final String license;
  final String languages;
  final String summary;

  /// Exact leaf filenames to extract from tar.bz2 (when non-empty).
  final List<String> extractFileNames;

  /// Relative subdirectories to preserve inside the pack (e.g. `espeak-ng-data`).
  final List<String> extractIncludeDirs;
  final int maxExtractedBytes;

  List<String> get allUrls => [downloadUrl, ...fallbackUrls];
}

const List<RecommendedGgufModel> kRecommendedGgufModels = [
  RecommendedGgufModel(
    id: 'qwen2.5-0.5b-q4km',
    name: 'Qwen2.5 0.5B Instruct (Q4_K_M)',
    fileName: 'qwen2.5-0.5b-instruct-q4_k_m.gguf',
    downloadUrl:
        'https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf',
    fallbackUrls: [
      'https://modelscope.cn/models/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/master/qwen2.5-0.5b-instruct-q4_k_m.gguf',
    ],
    approxSizeBytes: 491400032,
    estimatedPeakRamBytes: 980 * 1024 * 1024,
    license: 'Apache-2.0',
    languages: 'English · Hindi · Multilingual',
    summary:
        'Smallest & fastest. Fits RMX3853 (~7.1 GiB RAM) even with background apps open; lowest heat.',
  ),
  RecommendedGgufModel(
    id: 'qwen2.5-1.5b-q4km',
    name: 'Qwen2.5 1.5B Instruct (Q4_K_M)',
    fileName: 'qwen2.5-1.5b-instruct-q4_k_m.gguf',
    downloadUrl:
        'https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf',
    fallbackUrls: [
      'https://modelscope.cn/models/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/master/qwen2.5-1.5b-instruct-q4_k_m.gguf',
    ],
    approxSizeBytes: 1117320736,
    estimatedPeakRamBytes: 1750 * 1024 * 1024,
    license: 'Apache-2.0',
    languages: 'English · Hindi · Hinglish · Multilingual (151k vocab)',
    summary:
        'Recommended for stronger intent understanding & Hinglish/Marathi context (151,936-token vocabulary). Fits 7–8 GiB phones; close heavy apps if free RAM < 3.2 GiB.',
  ),
  RecommendedGgufModel(
    id: 'qwen2.5-3b-q4km',
    name: 'Qwen2.5 3B Instruct (Q4_K_M)',
    fileName: 'qwen2.5-3b-instruct-q4_k_m.gguf',
    downloadUrl:
        'https://huggingface.co/Qwen/Qwen2.5-3B-Instruct-GGUF/resolve/main/qwen2.5-3b-instruct-q4_k_m.gguf',
    fallbackUrls: [
      'https://modelscope.cn/models/Qwen/Qwen2.5-3B-Instruct-GGUF/resolve/master/qwen2.5-3b-instruct-q4_k_m.gguf',
    ],
    approxSizeBytes: 2104932768,
    estimatedPeakRamBytes: 3000 * 1024 * 1024,
    license: 'Qwen Research (non-commercial — review license)',
    languages: 'English · Hindi · Hinglish · Multilingual',
    summary:
        'Stronger reasoning, higher RAM/thermal usage. Close background apps on 7 GiB RAM devices.',
  ),
];

/// Verified catalog for Wake Word, VAD, ASR, Neural TTS, and Owner Voice.
const List<ModelCatalogEntry> kRecommendedRoleModels = [
  // --- WAKE WORD (KWS) ---
  ModelCatalogEntry(
    id: 'kws-gigaspeech-3.3m',
    role: ModelRole.kws,
    name: 'Zipformer2 GigaSpeech 3.3M (EN)',
    fileName: 'sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01.tar.bz2',
    format: ModelPackageFormat.tarBz2KwsPack,
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/kws-models/sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01.tar.bz2',
    approxSizeBytes: 17626723,
    expectedSha256: 'f170013b4716e41b62b9bfd809687c207cef798ef9bc6534d524e17af9b6561a',
    license: 'Apache-2.0 (k2-fsa/sherpa-onnx)',
    languages: 'English (open-vocabulary)',
    summary:
        'Standard dynamic-shape INT8 streaming wake-word pack (~5.0 MiB installed, verified on sherpa-onnx 2.0.4). Auto-loads 23 cold/blocked-nose robust "Hey NORYX" phonetic variants.',
    extractFileNames: [
      'encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      'decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      'joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      'tokens.txt',
      'keywords.txt',
    ],
    maxExtractedBytes: 192 * 1024 * 1024,
  ),

  // --- VOICE ACTIVITY DETECTION (VAD) ---
  ModelCatalogEntry(
    id: 'vad-silero-int8',
    role: ModelRole.vad,
    name: 'Silero VAD (int8, ultra-light)',
    fileName: 'silero_vad.int8.onnx',
    format: ModelPackageFormat.singleFile,
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.int8.onnx',
    approxSizeBytes: 212860,
    expectedSha256: 'c36d490aff5ab924ca6c7aeec4d8f6bd3d22db6fa17611b9c5b17eae58ac3a20',
    license: 'MIT (Silero / sherpa-onnx)',
    languages: 'Language-independent speech detection',
    summary: 'Tiny 208 KiB quantized speech-boundary detector. Stored & SHA-256 verified.',
  ),
  ModelCatalogEntry(
    id: 'vad-silero-fp32',
    role: ModelRole.vad,
    name: 'Silero VAD (FP32)',
    fileName: 'silero_vad.onnx',
    format: ModelPackageFormat.singleFile,
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx',
    approxSizeBytes: 643854,
    expectedSha256: '9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6',
    license: 'MIT (Silero / sherpa-onnx)',
    languages: 'Language-independent speech detection',
    summary: 'Full-precision 629 KiB speech-boundary detector. Stored & SHA-256 verified.',
  ),

  // --- SPEECH RECOGNITION (ASR) ---
  ModelCatalogEntry(
    id: 'asr-moonshine-tiny-en-int8',
    role: ModelRole.asr,
    name: 'Moonshine Tiny EN (quantized, fastest)',
    fileName: 'sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27.tar.bz2',
    format: ModelPackageFormat.tarBz2RolePack,
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27.tar.bz2',
    approxSizeBytes: 29858559,
    expectedSha256: '9ec31b342d8fa3240c3b81b8f82e1cf7e3ac467c93ca5a999b741d5887164f8d',
    license: 'MIT (Useful Sensors Moonshine / sherpa-onnx)',
    languages: 'English (ultra-fast variable-length encoder)',
    summary:
        'Recommended for fastest voice commands (~28.5 MiB). Unlike Whisper, compute scales with actual speech length instead of padding every clip to 30 seconds.',
    extractFileNames: [
      'encoder_model.ort',
      'decoder_model_merged.ort',
      'tokens.txt',
    ],
    maxExtractedBytes: 128 * 1024 * 1024,
  ),
  ModelCatalogEntry(
    id: 'asr-sense-voice-int8',
    role: ModelRole.asr,
    name: 'SenseVoice Small (int8, ultra-fast)',
    fileName: 'sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09.tar.bz2',
    format: ModelPackageFormat.tarBz2RolePack,
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09.tar.bz2',
    approxSizeBytes: 165783878,
    expectedSha256: '7305f7905bfcf77fa0b39388a313f3da35c68d971661a65475b56fb2162c8e63',
    license: 'MIT / FunAudioLLM (sherpa-onnx)',
    languages: 'English · Chinese · Japanese · Korean · Cantonese',
    summary:
        'Non-autoregressive encoder (~158 MiB archive) — ~10x faster than Whisper on short commands with built-in punctuation/ITN. Use Whisper for Hindi/Marathi.',
    extractFileNames: [
      'model.int8.onnx',
      'tokens.txt',
    ],
    maxExtractedBytes: 320 * 1024 * 1024,
  ),
  ModelCatalogEntry(
    id: 'asr-whisper-tiny-int8',
    role: ModelRole.asr,
    name: 'Whisper Tiny Multilingual (int8)',
    fileName: 'sherpa-onnx-whisper-tiny.tar.bz2',
    format: ModelPackageFormat.tarBz2RolePack,
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-whisper-tiny.tar.bz2',
    approxSizeBytes: 116204861,
    expectedSha256: 'c46116994e539aa165266d96b325252728429c12535eb9d8b6a2b10f129e66b1',
    license: 'MIT (OpenAI Whisper / sherpa-onnx)',
    languages: 'English · Hindi · Marathi · Hinglish',
    summary:
        'Extracts only int8 encoder/decoder + tokens (~104 MiB installed) to save storage. Fast multilingual offline ASR.',
    extractFileNames: [
      'tiny-encoder.int8.onnx',
      'tiny-decoder.int8.onnx',
      'tiny-tokens.txt',
    ],
    maxExtractedBytes: 256 * 1024 * 1024,
  ),
  ModelCatalogEntry(
    id: 'asr-whisper-base-int8',
    role: ModelRole.asr,
    name: 'Whisper Base Multilingual (int8)',
    fileName: 'sherpa-onnx-whisper-base.tar.bz2',
    format: ModelPackageFormat.tarBz2RolePack,
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-whisper-base.tar.bz2',
    approxSizeBytes: 207557382,
    expectedSha256: '911b2083efd7c0dca2ac3b358b75222660dc09fb716d64fbfc417ba6c99ff3de',
    license: 'MIT (OpenAI Whisper / sherpa-onnx)',
    languages: 'English · Hindi · Marathi · Hinglish',
    summary:
        'Higher accuracy on Hindi/Marathi/Hinglish than Tiny (~198 MiB archive). Extracts int8 files + tokens only.',
    extractFileNames: [
      'base-encoder.int8.onnx',
      'base-decoder.int8.onnx',
      'base-tokens.txt',
    ],
    maxExtractedBytes: 384 * 1024 * 1024,
  ),

  // --- NEURAL VOICE (TTS) ---
  ModelCatalogEntry(
    id: 'tts-piper-en-amy-int8',
    role: ModelRole.tts,
    name: 'Piper English US — Amy (low, int8)',
    fileName: 'vits-piper-en_US-amy-low-int8.tar.bz2',
    format: ModelPackageFormat.tarBz2RolePack,
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-en_US-amy-low-int8.tar.bz2',
    approxSizeBytes: 21099246,
    expectedSha256: '93070ac9fadf512e56c46bdd0c5d2ce96b424fdc4e683d560167410bd2c4df7d',
    license: 'See bundled MODEL_CARD (Piper/sherpa-onnx)',
    languages: 'English (US)',
    summary: 'Compact 20 MiB neural voice pack including espeak-ng-data.',
    extractFileNames: [
      'en_US-amy-low.onnx',
      'en_US-amy-low.onnx.json',
      'tokens.txt',
      'MODEL_CARD',
    ],
    extractIncludeDirs: ['espeak-ng-data'],
    maxExtractedBytes: 128 * 1024 * 1024,
  ),
  ModelCatalogEntry(
    id: 'tts-piper-hi-rohan-int8',
    role: ModelRole.tts,
    name: 'Piper Hindi — Rohan (medium, int8)',
    fileName: 'vits-piper-hi_IN-rohan-medium-int8.tar.bz2',
    format: ModelPackageFormat.tarBz2RolePack,
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-hi_IN-rohan-medium-int8.tar.bz2',
    approxSizeBytes: 21064499,
    expectedSha256: 'b306822fe16516d3c882e070a7205d781524bd9e8f2d121c3da3e504afe20e05',
    license: 'See bundled MODEL_CARD (Piper/sherpa-onnx)',
    languages: 'Hindi (Devanagari)',
    summary: 'Compact 20 MiB Hindi neural voice pack including espeak-ng-data.',
    extractFileNames: [
      'hi_IN-rohan-medium.onnx',
      'hi_IN-rohan-medium.onnx.json',
      'tokens.txt',
      'MODEL_CARD',
    ],
    extractIncludeDirs: ['espeak-ng-data'],
    maxExtractedBytes: 128 * 1024 * 1024,
  ),
  ModelCatalogEntry(
    id: 'tts-piper-hi-priyamvada-int8',
    role: ModelRole.tts,
    name: 'Piper Hindi — Priyamvada (medium, int8)',
    fileName: 'vits-piper-hi_IN-priyamvada-medium-int8.tar.bz2',
    format: ModelPackageFormat.tarBz2RolePack,
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-hi_IN-priyamvada-medium-int8.tar.bz2',
    approxSizeBytes: 21097319,
    expectedSha256: '2997c7bbc211e524af83dfdffe7712942f10bd76c079a526af2e09d1f36a92f2',
    license: 'See bundled MODEL_CARD (Piper/sherpa-onnx)',
    languages: 'Hindi (Devanagari)',
    summary: 'Compact 20 MiB alternate Hindi neural voice pack including espeak-ng-data.',
    extractFileNames: [
      'hi_IN-priyamvada-medium.onnx',
      'hi_IN-priyamvada-medium.onnx.json',
      'tokens.txt',
      'MODEL_CARD',
    ],
    extractIncludeDirs: ['espeak-ng-data'],
    maxExtractedBytes: 128 * 1024 * 1024,
  ),
  ModelCatalogEntry(
    id: 'tts-kokoro-en-int8',
    role: ModelRole.tts,
    name: 'Kokoro English v0.19 (int8, natural)',
    fileName: 'kokoro-int8-en-v0_19.tar.bz2',
    format: ModelPackageFormat.tarBz2RolePack,
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kokoro-int8-en-v0_19.tar.bz2',
    approxSizeBytes: 103248205,
    expectedSha256: 'c9f0dd393615805b0bab050c340834d5e684e732aec91c0e860cd30e982c08bd',
    license: 'Apache-2.0 (Kokoro / sherpa-onnx)',
    languages: 'English (multi-speaker)',
    summary:
        'Higher-prosody English neural voice pack (98.5 MiB archive). No official Marathi Piper TTS exists in sherpa-onnx yet.',
    maxExtractedBytes: 384 * 1024 * 1024,
  ),

  // --- OWNER VOICE VERIFICATION (SPEAKER) ---
  ModelCatalogEntry(
    id: 'speaker-wespeaker-campplus-en',
    role: ModelRole.speaker,
    name: 'WeSpeaker VoxCeleb CAM++ (16 kHz)',
    fileName: 'wespeaker_en_voxceleb_CAM__.onnx',
    format: ModelPackageFormat.singleFile,
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/wespeaker_en_voxceleb_CAM%2B%2B.onnx',
    approxSizeBytes: 29281675,
    expectedSha256: '00eddc01af58afef93d870df1138e41711619b4b7c1c505b48106ee003daa833',
    license: 'Apache-2.0 (WeSpeaker / sherpa-onnx)',
    languages: 'Speaker embedding (personalization only — NOT auth)',
    summary:
        'Recommended compact 27.9 MiB speaker embedding model. Validated via SpeakerModelPack; never grants authorization.',
  ),
  ModelCatalogEntry(
    id: 'speaker-3dspeaker-campplus-zh-en',
    role: ModelRole.speaker,
    name: '3D-Speaker CAM++ Common Advanced (16 kHz)',
    fileName: '3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx',
    format: ModelPackageFormat.singleFile,
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx',
    approxSizeBytes: 28281165,
    expectedSha256: '53cab20ba8f2eb2f6e2d89ecc18e88ef3222169b61b4419cbc13666744a4574b',
    license: 'Apache-2.0 (3D-Speaker / sherpa-onnx)',
    languages: 'Bilingual speaker embedding (personalization only)',
    summary:
        '27.0 MiB alternative speaker embedding model. Validated via SpeakerModelPack; cross-language HI/MR accuracy unverified.',
  ),
  ModelCatalogEntry(
    id: 'speaker-3dspeaker-eres2net-en',
    role: ModelRole.speaker,
    name: '3D-Speaker ERes2Net VoxCeleb (16 kHz)',
    fileName: '3dspeaker_speech_eres2net_sv_en_voxceleb_16k.onnx',
    format: ModelPackageFormat.singleFile,
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_eres2net_sv_en_voxceleb_16k.onnx',
    approxSizeBytes: 26485264,
    expectedSha256: 'c4947caf150b8502fdd75bbe4089b971ab1ec42e90ee3ba547faca2cde44d9ee',
    license: 'Apache-2.0 (3D-Speaker / sherpa-onnx)',
    languages: 'Speaker embedding (personalization only)',
    summary:
        '25.3 MiB ERes2Net speaker embedding model. Validated via SpeakerModelPack; cross-language HI/MR accuracy unverified.',
  ),
];

List<ModelCatalogEntry> catalogEntriesForRole(ModelRole role) =>
    kRecommendedRoleModels.where((entry) => entry.role == role).toList(growable: false);

/// Local-only metadata for NORYX's custom finetuned artifacts (no remote URL).
///
/// Verified directly against `ml/trained_artifacts/SHA256SUMS.txt` and
/// documented in `reports/FINETUNED_MODEL_REPORT.md`. These binaries are
/// excluded from git via `.gitignore` and are NEVER silently downloaded or
/// given placeholder URLs.
///
/// SECURITY BOUNDARY:
/// - In 489-example OOD evaluation (`eval_after_sft_dpo.json`), the finetuned
///   GGUF reported `call_confirmation_flag_rate = 0.9279` and
///   `safety_refusal_rate = 0.8333` (both < 1.0).
/// - NEVER trust `needs_confirmation: false` from model output. Confirmation
///   and refusal gates MUST remain hard-enforced by `ActionSecurityService` and
///   `ActionRouter`.
const String kFinetunedLocalModelId = 'noryx-qwen2.5-0.5b-q4km-finetuned';
const String kFinetunedLocalModelName =
    'NORYX Qwen2.5 0.5B Finetuned (SFT+DPO, Q4_K_M)';
const String kFinetunedLocalModelFileName = 'noryx-qwen2.5-0.5b-q4_k_m.gguf';
const int kFinetunedLocalModelSizeBytes = 397813184;
const String kFinetunedLocalModelSha256 =
    '5809119d23f30f30a7254fe9f6dcb41b7dee2e51bb236048ec6a59dd9056e7b7';
// Conservative estimate matching the stock Qwen2.5 0.5B Q4_K_M catalog entry.
const int kFinetunedLocalModelEstimatedPeakRamBytes = 980 * 1024 * 1024;

const String kFinetunedIntentOnnxId = 'noryx-intent-distilbert-int8';
const String kFinetunedIntentOnnxName =
    'NORYX Intent Classifier (DistilBERT Multilingual, INT8 ONNX)';
const String kFinetunedIntentOnnxFileName = 'noryx_intent_int8.onnx';
const int kFinetunedIntentOnnxSizeBytes = 135735083;
const String kFinetunedIntentOnnxSha256 =
    '16f14c84177a9d61b281465d0df9b9c7e23c25b67fbd5cd2522946ff1e9a9234';

/// Metadata descriptor for a locally imported custom model artifact that has
/// no remote download URL.
class LocalCustomModelMetadata {
  const LocalCustomModelMetadata({
    required this.id,
    required this.name,
    required this.fileName,
    required this.sizeBytes,
    required this.sha256,
    required this.format,
    required this.languages,
    required this.summary,
    this.estimatedPeakRamBytes,
  });

  final String id;
  final String name;
  final String fileName;
  final int sizeBytes;
  final String sha256;
  final ModelPackageFormat format;
  final String languages;
  final String summary;
  final int? estimatedPeakRamBytes;
}

/// Verified locally-trained NORYX model artifacts (intentionally kept separate
/// from [kRecommendedGgufModels] and [kRecommendedRoleModels] so no remote URL
/// is fabricated).
const List<LocalCustomModelMetadata> kLocalFinetunedModels = [
  LocalCustomModelMetadata(
    id: kFinetunedLocalModelId,
    name: kFinetunedLocalModelName,
    fileName: kFinetunedLocalModelFileName,
    sizeBytes: kFinetunedLocalModelSizeBytes,
    sha256: kFinetunedLocalModelSha256,
    format: ModelPackageFormat.gguf,
    languages:
        'English · Hindi (Devanagari) · Hinglish · Marathi (Devanagari & Roman)',
    estimatedPeakRamBytes: kFinetunedLocalModelEstimatedPeakRamBytes,
    summary:
        'Local-only import (no remote URL). 27-intent JSON router + UI-agent GGUF '
        '(89.98% OOD acc, 0.8851 macro F1, 100% valid JSON; UI agent 99.06% action acc). '
        'Safety & confirmation gates remain hard-enforced by ActionSecurityService.',
  ),
  LocalCustomModelMetadata(
    id: kFinetunedIntentOnnxId,
    name: kFinetunedIntentOnnxName,
    fileName: kFinetunedIntentOnnxFileName,
    sizeBytes: kFinetunedIntentOnnxSizeBytes,
    sha256: kFinetunedIntentOnnxSha256,
    format: ModelPackageFormat.singleFile,
    languages:
        'English · Hindi (Devanagari) · Hinglish · Marathi (Devanagari & Roman)',
    summary:
        'Local-only artifact (no remote URL, not auto-bundled in APK). '
        'DistilBERT multilingual 27-intent INT8 ONNX classifier '
        '(89.37% OOD acc, 0.8725 macro F1, T=0.7016).',
  ),
];

/// Local-only metadata for bundled custom/upgraded English voice packs shipped
/// inside the APK (intentionally kept separate from [kRecommendedRoleModels] so
/// no remote URL is fabricated).
class LocalBundledVoiceMetadata {
  const LocalBundledVoiceMetadata({
    required this.id,
    required this.role,
    required this.name,
    required this.sizeBytes,
    required this.license,
    required this.languages,
    required this.summary,
  });

  final String id;
  final ModelRole role;
  final String name;
  final int sizeBytes;
  final String license;
  final String languages;
  final String summary;
}

const String kBundledDistilSmallEnId = 'asr-whisper-distil-small-en-int8';
const String kBundledMoonshineBaseEnId = 'asr-moonshine-base-en-quantized';
const String kBundledKokoroV1EnId = 'tts-kokoro-v1-en-int8';

/// Retired bundled IDs replaced in `2026-12-26.1` / `2026-12-26.2`.
const Set<String> kRetiredBundledModelIds = <String>{
  'asr-whisper-base-int8',
  'asr-whisper-base-en-robust-int8',
  'tts-kokoro-en-int8',
  'tts-piper-hi-rohan-int8',
};

const List<LocalBundledVoiceMetadata> kLocalBundledVoiceModels = [
  LocalBundledVoiceMetadata(
    id: kBundledDistilSmallEnId,
    role: ModelRole.asr,
    name: 'Whisper Distil-Small EN (int8, accent default)',
    sizeBytes: 298876082,
    license: 'MIT (Hugging Face Distil-Whisper / OpenAI / sherpa-onnx)',
    languages: 'English (real Indian / South-Asian accent + noisy)',
    summary:
        'Default speech recognizer. Cuts real accent WER from 23.29% to 16.76% and noisy WER from 20.32% to 13.45% (4.33% clean, 11.27% overall).',
  ),
  LocalBundledVoiceMetadata(
    id: kBundledMoonshineBaseEnId,
    role: ModelRole.asr,
    name: 'Moonshine Base EN (quantized, fast)',
    sizeBytes: 141300566,
    license: 'MIT (Useful Sensors Moonshine / sherpa-onnx)',
    languages: 'English (fast clean speech)',
    summary:
        'Optional fast clean-room mode (2.96% clean WER, 3.2× faster than Distil-Small, 23.29% real accent / 20.32% noisy).',
  ),
  LocalBundledVoiceMetadata(
    id: kBundledKokoroV1EnId,
    role: ModelRole.tts,
    name: 'Kokoro v1.0 EN (int8, natural)',
    sizeBytes: 166353519,
    license: 'Apache-2.0 (Kokoro / sherpa-onnx)',
    languages: 'English (5 natural voices)',
    summary:
        'Default natural neural voice with espeak-ng-data, custom NORYX lexicon, af_heart (sid 3, 1.08×), and sentence-chunked playback.',
  ),
];

List<LocalBundledVoiceMetadata> localBundledVoiceEntriesForRole(ModelRole role) =>
    kLocalBundledVoiceModels.where((entry) => entry.role == role).toList(growable: false);

/// Returns `true` when [fileName] (basename or path) matches the known local
/// finetuned NORYX GGUF filename (`noryx-qwen2.5-0.5b-q4_k_m.gguf`).
bool isKnownFinetunedLocalModelFile(String fileName) {
  final normalized = fileName.replaceAll('\\', '/');
  final leaf = normalized.split('/').last.toLowerCase();
  return leaf == kFinetunedLocalModelFileName.toLowerCase();
}
