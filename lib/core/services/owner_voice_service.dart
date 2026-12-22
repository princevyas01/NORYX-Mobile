import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../bridges/noryx_speaker_bridge.dart';
import '../models/speaker_model_pack.dart';

/// Prompts adapted directly from desktop j2.0 speaker_verification.py.
const List<String> kOwnerEnrollmentPrompts = [
  'Hey NORYX, stay completely local on my phone.',
  'Open WhatsApp and check my battery status.',
  'Create a quick note about my project meeting.',
  'Turn on Bluetooth settings at normal speaking speed.',
  'Verify my voice clearly with steady natural tone.',
];

class SpeakerVerificationResult {
  const SpeakerVerificationResult({
    required this.accepted,
    required this.score,
    required this.threshold,
    required this.voicedSeconds,
    required this.reason,
  });

  final bool accepted;
  final double score;
  final double threshold;
  final double voicedSeconds;
  final String reason;

  /// Hard invariant: speaker matching is personalization only, never auth.
  bool get mayAuthorizeAction => false;
}

class OwnerEnrollmentResult {
  const OwnerEnrollmentResult({
    required this.accepted,
    required this.sampleCount,
    required this.requiredSamples,
    required this.voicedSeconds,
    required this.message,
  });

  final bool accepted;
  final int sampleCount;
  final int requiredSamples;
  final double voicedSeconds;
  final String message;
}

/// Real on-device owner voice enrollment & verification powered by
/// `sherpa_onnx.SpeakerEmbeddingExtractor` (WeSpeaker / 3D-Speaker ONNX)
/// and Android Keystore AES-256-GCM encrypted embedding storage.
///
/// Raw PCM audio is discarded in memory immediately after computing the
/// L2-normalized embedding — no recordings are ever written to disk.
class OwnerVoiceService {
  OwnerVoiceService._();
  static final instance = OwnerVoiceService._();

  static const int requiredSamples = 5;
  static const int sampleRate = 16000;
  static const double minEnrollVoicedSeconds = 0.85;
  static const double minVerifyVoicedSeconds = 0.55;
  static const double defaultThreshold = 0.40;
  static const double minSampleConsistency = 0.45;

  final List<Float32List> _pendingEmbeddings = [];
  double _threshold = defaultThreshold;

  double get threshold => _threshold;
  int get pendingSampleCount => _pendingEmbeddings.length;
  bool get hasEnoughSamples => _pendingEmbeddings.length >= requiredSamples;

  void setThreshold(double value) {
    _threshold = value.clamp(0.25, 0.85);
  }

  void cancelEnrollment() {
    for (final vec in _pendingEmbeddings) {
      vec.fillRange(0, vec.length, 0);
    }
    _pendingEmbeddings.clear();
  }

  /// Inspects the single verified `.onnx` speaker model in `models/speaker/`.
  Future<SpeakerModelPack?> inspectActiveSpeakerModel() async {
    try {
      final support = await getApplicationSupportDirectory();
      final dir = Directory(p.join(support.path, 'models', 'speaker'));
      if (!await dir.exists()) return null;
      return await SpeakerModelPack.inspect(dir);
    } catch (_) {
      return null;
    }
  }

  Future<bool> hasEnrolledProfile() async {
    try {
      final ids = await NoryxSpeakerBridge.instance.listProfiles();
      return ids.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Computes an embedding from in-memory PCM16 mono float samples [-1, 1],
  /// validates duration/RMS/consistency, and discards the raw audio immediately.
  Future<OwnerEnrollmentResult> addEnrollmentSample(Float32List audio16k) async {
    final pack = await inspectActiveSpeakerModel();
    if (pack == null) {
      return OwnerEnrollmentResult(
        accepted: false,
        sampleCount: _pendingEmbeddings.length,
        requiredSamples: requiredSamples,
        voicedSeconds: 0,
        message: 'Download an Owner Verification model in Model Manager first.',
      );
    }
    final (vec, voicedSec, err) = await _extractEmbedding(
      modelPath: pack.file.path,
      audio16k: audio16k,
      minVoicedSeconds: minEnrollVoicedSeconds,
    );
    if (vec == null) {
      return OwnerEnrollmentResult(
        accepted: false,
        sampleCount: _pendingEmbeddings.length,
        requiredSamples: requiredSamples,
        voicedSeconds: voicedSec,
        message: err,
      );
    }

    if (_pendingEmbeddings.length >= 2) {
      final mean = _centroid(_pendingEmbeddings);
      final consistency = _cosine(mean, vec);
      if (consistency < minSampleConsistency) {
        vec.fillRange(0, vec.length, 0);
        return OwnerEnrollmentResult(
          accepted: false,
          sampleCount: _pendingEmbeddings.length,
          requiredSamples: requiredSamples,
          voicedSeconds: voicedSec,
          message:
              'Sample rejected (consistency ${consistency.toStringAsFixed(2)} < ${minSampleConsistency.toStringAsFixed(2)}). Speak clearly in the same voice.',
        );
      }
    }

    _pendingEmbeddings.add(vec);
    final count = _pendingEmbeddings.length;
    return OwnerEnrollmentResult(
      accepted: true,
      sampleCount: count,
      requiredSamples: requiredSamples,
      voicedSeconds: voicedSec,
      message: count >= requiredSamples
          ? 'Captured $count/$requiredSamples (${voicedSec.toStringAsFixed(1)}s). Tap Save encrypted profile.'
          : 'Captured sample $count/$requiredSamples (${voicedSec.toStringAsFixed(1)}s voiced).',
    );
  }

  /// Averages pending embeddings into one L2-normalized centroid and stores it
  /// encrypted via Android Keystore AES-256-GCM (zero raw audio stored).
  Future<({String profileId, double meanConsistency})> finalizeAndSaveEnrollment() async {
    if (_pendingEmbeddings.length < requiredSamples) {
      throw StateError('Record at least $requiredSamples samples before saving.');
    }
    final pack = await inspectActiveSpeakerModel();
    if (pack == null) {
      throw StateError('Owner Verification model is missing. Download it in Model Manager.');
    }
    final centroid = _centroid(_pendingEmbeddings);
    var sumCons = 0.0;
    for (final v in _pendingEmbeddings) {
      sumCons += _cosine(centroid, v);
    }
    final meanConsistency = sumCons / _pendingEmbeddings.length;

    // Replace prior profile cleanly so only the latest enrolled owner matches.
    await NoryxSpeakerBridge.instance.deleteAllProfiles();
    final id = await NoryxSpeakerBridge.instance.saveProfile(
      engineId: pack.name,
      modelSha256: pack.sha256,
      embedding: centroid.toList(growable: false),
    );
    cancelEnrollment();
    return (profileId: id, meanConsistency: meanConsistency);
  }

  /// Compares probe speech against the encrypted owner profile using cosine similarity.
  Future<SpeakerVerificationResult> verifyAudio(Float32List audio16k) async {
    final pack = await inspectActiveSpeakerModel();
    if (pack == null) {
      return SpeakerVerificationResult(
        accepted: false,
        score: 0,
        threshold: _threshold,
        voicedSeconds: 0,
        reason: 'Owner voice model missing. Re-download it in Model Manager or delete the profile in Security Centre.',
      );
    }
    final profiles = await NoryxSpeakerBridge.instance.loadProfiles();
    final matching = profiles.where((p) => p.modelSha256 == pack.sha256).toList();
    if (matching.isEmpty) {
      return SpeakerVerificationResult(
        accepted: false,
        score: 0,
        threshold: _threshold,
        voicedSeconds: 0,
        reason: 'No enrolled owner voice profile for this speaker model.',
      );
    }

    final (probe, voicedSec, err) = await _extractEmbedding(
      modelPath: pack.file.path,
      audio16k: audio16k,
      minVoicedSeconds: minVerifyVoicedSeconds,
    );
    if (probe == null) {
      return SpeakerVerificationResult(
        accepted: false,
        score: 0,
        threshold: _threshold,
        voicedSeconds: voicedSec,
        reason: err,
      );
    }

    var best = -1.0;
    for (final prof in matching) {
      if (prof.embedding.length != probe.length) continue;
      final score = _cosine(Float32List.fromList(prof.embedding), probe);
      if (score > best) best = score;
    }
    probe.fillRange(0, probe.length, 0);
    final accepted = best >= _threshold;
    return SpeakerVerificationResult(
      accepted: accepted,
      score: best.clamp(-1.0, 1.0),
      threshold: _threshold,
      voicedSeconds: voicedSec,
      reason: accepted
          ? 'Owner voice matched (${best.toStringAsFixed(2)} >= ${_threshold.toStringAsFixed(2)}).'
          : 'Owner voice not recognized (${best.toStringAsFixed(2)} < ${_threshold.toStringAsFixed(2)}).',
    );
  }

  /// Trims silence by per-frame RMS (matching j2.0 `_energy_trim`) and runs
  /// `sherpa_onnx.SpeakerEmbeddingExtractor` inside a short-lived isolate.
  static Future<(Float32List?, double, String)> _extractEmbedding({
    required String modelPath,
    required Float32List audio16k,
    required double minVoicedSeconds,
  }) async {
    final trimmed = energyTrim(audio16k);
    final voicedSeconds = trimmed.length / sampleRate;
    if (voicedSeconds < minVoicedSeconds) {
      return (
        null,
        voicedSeconds,
        'Speech too short (${voicedSeconds.toStringAsFixed(2)}s < ${minVoicedSeconds.toStringAsFixed(2)}s). Speak a bit longer.',
      );
    }
    var sumSq = 0.0;
    for (var i = 0; i < trimmed.length; i++) {
      sumSq += trimmed[i] * trimmed[i];
    }
    final rms = math.sqrt(sumSq / trimmed.length);
    if (rms < 0.004) {
      return (null, voicedSeconds, 'Microphone input too quiet (RMS ${rms.toStringAsFixed(4)}).');
    }
    final normalized = Float32List(trimmed.length);
    final gain = rms < 0.08 ? math.min(6.0, 0.08 / rms) : 1.0;
    for (var i = 0; i < trimmed.length; i++) {
      normalized[i] = (trimmed[i] * gain).clamp(-0.95, 0.95);
    }

    try {
      final raw = await Isolate.run<Float32List>(() async {
        await sherpa.initBindingsAsync();
        final extractor = sherpa.SpeakerEmbeddingExtractor(
          config: sherpa.SpeakerEmbeddingExtractorConfig(
            model: modelPath,
            numThreads: 2,
            debug: false,
            provider: 'cpu',
          ),
        );
        final stream = extractor.createStream();
        try {
          stream.acceptWaveform(samples: normalized, sampleRate: sampleRate);
          stream.inputFinished();
          if (!extractor.isReady(stream)) return Float32List(0);
          return extractor.compute(stream);
        } finally {
          stream.free();
          extractor.free();
        }
      });
      if (raw.isEmpty) {
        return (null, voicedSeconds, 'Not enough speech frames for embedding extraction.');
      }
      return (_l2Normalize(raw), voicedSeconds, 'ok');
    } catch (error) {
      return (null, voicedSeconds, 'Speaker model error: $error');
    }
  }

  /// Exact Dart port of j2.0 `_energy_trim(frame=320, rms_floor=0.01)`.
  static Float32List energyTrim(Float32List arr, {int frame = 320, double rmsFloor = 0.01}) {
    if (arr.isEmpty) return arr;
    final nFrames = arr.length ~/ frame;
    if (nFrames == 0) return arr;
    var first = -1;
    var last = -1;
    for (var f = 0; f < nFrames; f++) {
      var sumSq = 0.0;
      final base = f * frame;
      for (var i = 0; i < frame; i++) {
        final v = arr[base + i];
        sumSq += v * v;
      }
      if (math.sqrt(sumSq / frame) >= rmsFloor) {
        if (first == -1) first = f;
        last = f;
      }
    }
    if (first == -1) return Float32List(0);
    final start = first * frame;
    final end = math.min(arr.length, (last + 2) * frame);
    return Float32List.fromList(arr.sublist(start, end));
  }

  static Float32List _l2Normalize(Float32List vec) {
    var sumSq = 0.0;
    for (var i = 0; i < vec.length; i++) {
      sumSq += vec[i] * vec[i];
    }
    final norm = math.sqrt(sumSq);
    if (norm <= 1e-8) return vec;
    final out = Float32List(vec.length);
    for (var i = 0; i < vec.length; i++) {
      out[i] = vec[i] / norm;
    }
    return out;
  }

  static Float32List _centroid(List<Float32List> vectors) {
    final dim = vectors.first.length;
    final acc = Float32List(dim);
    for (final v in vectors) {
      for (var i = 0; i < dim; i++) {
        acc[i] += v[i];
      }
    }
    for (var i = 0; i < dim; i++) {
      acc[i] /= vectors.length;
    }
    return _l2Normalize(acc);
  }

  static double _cosine(Float32List a, Float32List b) {
    var dot = 0.0;
    final len = math.min(a.length, b.length);
    for (var i = 0; i < len; i++) {
      dot += a[i] * b[i];
    }
    return dot;
  }
}
