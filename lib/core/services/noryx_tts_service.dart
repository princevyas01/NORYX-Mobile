import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../models/noryx_state.dart';
import 'android_bridge.dart';
import 'local_runtime_preferences.dart';

class TtsSpeakResult {
  const TtsSpeakResult({
    required this.spoken,
    required this.engineLabel,
    this.error,
  });

  final bool spoken;
  final String engineLabel;
  final String? error;
}

class _TtsModelDescriptor {
  const _TtsModelDescriptor({
    required this.kind,
    required this.id,
    required this.model,
    required this.tokens,
    this.voices = '',
  });

  /// 'kokoro' or 'vits'
  final String kind;
  final String id;
  final String model;
  final String tokens;
  final String voices;
}

/// Real offline TTS service for NORYX Mobile.
///
/// Primary: sherpa-onnx 2.0.4 neural TTS (**Kokoro v0.19** and **Piper/VITS**)
/// using the bundled verified `assets/tts/lexicon-en-us.txt` (because
/// sherpa-onnx >= 2.0.0 ignores `espeak-ng-data` / `dataDir`).
///
/// Fallback: strictly offline Android `TextToSpeech` (`!isNetworkConnectionRequired`
/// voices ONLY — never cloud/network voices) so NORYX speaks clearly right away
/// even before Kokoro/Piper is downloaded or when speaking Devanagari text.
class NoryxTtsService {
  NoryxTtsService._();
  static final instance = NoryxTtsService._();

  static const String _lexiconAsset = 'assets/tts/lexicon-en-us.txt';
  static const int _lexiconSchemaVersion = 2; // bump if custom words change

  final AndroidBridge _bridge = AndroidBridge();
  final ValueNotifier<bool> voiceRepliesEnabled = ValueNotifier<bool>(true);
  final ValueNotifier<bool> useOfflineDeviceFallback = ValueNotifier<bool>(true);
  final ValueNotifier<String> activeEngineLabel = ValueNotifier<String>('Ready (offline)');
  final ValueNotifier<String?> lastError = ValueNotifier<String?>(null);
  final ValueNotifier<bool> isSpeaking = ValueNotifier<bool>(false);

  String? _cachedLexiconPath;

  Future<String> _ensureLexiconPath() async {
    if (_cachedLexiconPath != null && await File(_cachedLexiconPath!).exists()) {
      return _cachedLexiconPath!;
    }
    final support = await getApplicationSupportDirectory();
    final ttsDir = Directory(p.join(support.path, 'models', 'tts'));
    await ttsDir.create(recursive: true);
    final outFile = File(p.join(ttsDir.path, 'noryx-lexicon-en-us-v$_lexiconSchemaVersion.txt'));
    if (!await outFile.exists() || (await outFile.length()) < 1000000) {
      final data = await rootBundle.load(_lexiconAsset);
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final tmp = File('${outFile.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(outFile.path);
    }
    _cachedLexiconPath = outFile.path;
    return outFile.path;
  }

  Future<_TtsModelDescriptor?> _findTtsModel() async {
    final support = await getApplicationSupportDirectory();
    final ttsRoot = Directory(p.join(support.path, 'models', 'tts'));
    if (!await ttsRoot.exists()) return null;
    final selectedId = await LocalRuntimePreferences.instance.readSelectedRoleModel(ModelRole.tts);
    final dirs = ttsRoot.listSync(followLinks: false).whereType<Directory>().toList();
    if (selectedId != null) {
      dirs.sort((a, b) => p.basename(a.path) == selectedId
          ? -1
          : p.basename(b.path) == selectedId
              ? 1
              : 0);
    }
    for (final dir in dirs) {
      final files = dir.listSync(followLinks: false).whereType<File>().toList();
      final tokens = files.where((f) => p.basename(f.path) == 'tokens.txt').firstOrNull;
      final model = files.where((f) => p.basename(f.path).endsWith('.onnx')).firstOrNull;
      if (model == null || tokens == null) continue;
      final voices = files.where((f) => p.basename(f.path) == 'voices.bin').firstOrNull;
      final id = p.basename(dir.path);
      if (voices != null || id.toLowerCase().contains('kokoro')) {
        if (voices != null) {
          return _TtsModelDescriptor(
            kind: 'kokoro',
            id: id,
            model: model.path,
            tokens: tokens.path,
            voices: voices.path,
          );
        }
        continue;
      }
      return _TtsModelDescriptor(
        kind: 'vits',
        id: id,
        model: model.path,
        tokens: tokens.path,
      );
    }
    return null;
  }

  /// Cleans markdown, URLs, symbols, and long text so speech sounds natural.
  static String prepareForSpeech(String raw) {
    var text = raw.trim();
    if (text.isEmpty) return '';
    text = text
        .replaceAll(RegExp(r'https?://\S+'), 'link')
        .replaceAll(RegExp(r'[*_`#>\[\]]+'), ' ')
        .replaceAll('·', ', ')
        .replaceAll('→', ' to ')
        .replaceAll('%', ' percent ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (text.length > 320) {
      final cut = text.lastIndexOf('.', 300);
      text = cut > 80 ? text.substring(0, cut + 1) : '${text.substring(0, 300)}.';
    }
    return text;
  }

  static bool _containsDevanagari(String text) =>
      RegExp(r'[\u0900-\u097F]').hasMatch(text);

  Future<TtsSpeakResult> speak(String rawText, {double speed = 1.0}) async {
    final text = prepareForSpeech(rawText);
    if (text.isEmpty) {
      return const TtsSpeakResult(spoken: false, engineLabel: 'Empty');
    }
    isSpeaking.value = true;
    lastError.value = null;
    try {
      final hasDevanagari = _containsDevanagari(text);
      String? neuralError;

      // 1. Try bundled sherpa-onnx neural TTS (Kokoro or Piper) with lexicon-en-us.txt
      if (!hasDevanagari) {
        final desc = await _findTtsModel();
        if (desc != null) {
          try {
            final lexiconPath = await _ensureLexiconPath();
            final audio = await Isolate.run<({Uint8List pcm16, int sampleRate})>(() async {
              await sherpa.initBindingsAsync();
              final modelConfig = desc.kind == 'kokoro'
                  ? sherpa.OfflineTtsModelConfig(
                      kokoro: sherpa.OfflineTtsKokoroModelConfig(
                        model: desc.model,
                        voices: desc.voices,
                        tokens: desc.tokens,
                        lexicon: lexiconPath,
                      ),
                      numThreads: 2,
                      provider: 'cpu',
                    )
                  : sherpa.OfflineTtsModelConfig(
                      vits: sherpa.OfflineTtsVitsModelConfig(
                        model: desc.model,
                        tokens: desc.tokens,
                        lexicon: lexiconPath,
                      ),
                      numThreads: 2,
                      provider: 'cpu',
                    );
              final tts = sherpa.OfflineTts(sherpa.OfflineTtsConfig(model: modelConfig));
              try {
                final generated = tts.generate(text: text, sid: 0, speed: speed);
                final src = generated.samples;
                final pcm = Uint8List(src.length * 2);
                final bd = ByteData.sublistView(pcm);
                for (var i = 0; i < src.length; i++) {
                  final clamped = src[i].clamp(-1.0, 1.0);
                  bd.setInt16(i * 2, (clamped * 32767.0).round(), Endian.little);
                }
                return (
                  pcm16: pcm,
                  sampleRate: generated.sampleRate,
                );
              } finally {
                tts.free();
              }
            }).timeout(const Duration(seconds: 20));
            if (audio.pcm16.isNotEmpty && audio.sampleRate > 0) {
              final label = desc.kind == 'kokoro' ? 'Kokoro Neural' : 'Piper Neural';
              activeEngineLabel.value = label;
              await _bridge
                  .playPcm16(pcm16: audio.pcm16, sampleRate: audio.sampleRate)
                  .timeout(const Duration(seconds: 18));
              return TtsSpeakResult(spoken: true, engineLabel: label);
            }
            neuralError = 'Neural TTS (${desc.id}) returned empty audio.';
          } catch (e) {
            neuralError = 'Neural TTS (${desc.id}) failed: $e';
          }
        }
      }

      // 2. Strictly offline Android TextToSpeech fallback (!isNetworkConnectionRequired ONLY)
      if (useOfflineDeviceFallback.value) {
        try {
          final ok = await _bridge
              .speakOfflineSystemTts(
                text: text,
                langTag: hasDevanagari ? 'hi-IN' : 'en-IN',
                speed: speed,
              )
              .timeout(const Duration(seconds: 15), onTimeout: () => false);
          if (ok) {
            const label = 'Device Offline Voice';
            activeEngineLabel.value = label;
            if (neuralError != null) lastError.value = neuralError;
            return TtsSpeakResult(spoken: true, engineLabel: label, error: neuralError);
          }
        } catch (e) {
          neuralError = neuralError ?? 'Device offline TTS failed: $e';
        }
      }

      final msg = neuralError ?? 'No offline TTS voice available. Download Kokoro or Piper in Model Manager.';
      lastError.value = msg;
      activeEngineLabel.value = 'Voice unavailable';
      return TtsSpeakResult(spoken: false, engineLabel: 'Unavailable', error: msg);
    } finally {
      isSpeaking.value = false;
    }
  }

  Future<void> stop() async {
    isSpeaking.value = false;
    try { await _bridge.stopPcm(); } catch (_) {}
    try { await _bridge.stopOfflineSystemTts(); } catch (_) {}
  }
}
