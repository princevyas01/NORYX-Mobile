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

  String get cacheKey => '$kind|$id|$model|$tokens|$voices';
}

/// Reusable isolate holding a loaded Kokoro/Piper neural TTS engine with a
/// 60-second idle auto-unload timer so follow-up replies speak almost instantly
/// without keeping TTS permanently resident in RAM.
class _WarmTtsWorker {
  Isolate? _isolate;
  SendPort? _commands;
  ReceivePort? _events;
  StreamSubscription<Object?>? _eventSub;
  Completer<void>? _ready;
  Completer<({Uint8List pcm16, int sampleRate})>? _pendingSynth;
  String? _loadedKey;
  Timer? _idleTimer;
  static const Duration _idleUnloadAfter = Duration(seconds: 60);

  bool get isLoaded => _isolate != null && _commands != null;

  Future<({Uint8List pcm16, int sampleRate})> synthesize({
    required _TtsModelDescriptor desc,
    required String lexiconPath,
    required String text,
    required double speed,
  }) async {
    _idleTimer?.cancel();
    final key = '${desc.cacheKey}|$lexiconPath';
    if (_loadedKey != key || !isLoaded) {
      await unload();
      await _spawn(desc: desc, lexiconPath: lexiconPath, key: key);
    }
    final cmd = _commands;
    if (cmd == null) {
      throw StateError('TTS worker failed to start.');
    }
    final completer = Completer<({Uint8List pcm16, int sampleRate})>();
    _pendingSynth = completer;
    cmd.send({'type': 'synth', 'text': text, 'speed': speed});
    try {
      return await completer.future.timeout(const Duration(seconds: 20));
    } finally {
      _pendingSynth = null;
      _idleTimer?.cancel();
      _idleTimer = Timer(_idleUnloadAfter, () {
        unawaited(unload());
      });
    }
  }

  Future<void> _spawn({
    required _TtsModelDescriptor desc,
    required String lexiconPath,
    required String key,
  }) async {
    final events = ReceivePort();
    _events = events;
    _ready = Completer<void>();
    _eventSub = events.listen((msg) {
      if (msg == null) {
        if (!(_ready?.isCompleted ?? true)) {
          _ready!.completeError(StateError('TTS isolate exited unexpectedly.'));
        }
        if (!(_pendingSynth?.isCompleted ?? true)) {
          _pendingSynth!.completeError(StateError('TTS isolate exited during synthesis.'));
        }
        return;
      }
      if (msg is List && msg.length >= 2) {
        final err = StateError('TTS isolate error: ${msg.join(' ')}');
        if (!(_ready?.isCompleted ?? true)) {
          _ready!.completeError(err);
        } else if (!(_pendingSynth?.isCompleted ?? true)) {
          _pendingSynth!.completeError(err);
        }
        return;
      }
      if (msg is! Map) return;
      switch (msg['type']) {
        case 'ready':
          _commands = msg['commandPort'] as SendPort?;
          _loadedKey = key;
          if (!(_ready?.isCompleted ?? true)) _ready!.complete();
          break;
        case 'audio':
          if (!(_pendingSynth?.isCompleted ?? true)) {
            _pendingSynth!.complete((
              pcm16: msg['pcm16'] as Uint8List,
              sampleRate: msg['sampleRate'] as int,
            ));
          }
          break;
        case 'error':
          final err = StateError('${msg['message'] ?? 'TTS error'}');
          if (!(_ready?.isCompleted ?? true)) {
            _ready!.completeError(err);
          } else if (!(_pendingSynth?.isCompleted ?? true)) {
            _pendingSynth!.completeError(err);
          }
          break;
      }
    });
    _isolate = await Isolate.spawn<Map<String, Object?>>(
      _ttsWorkerMain,
      {
        'events': events.sendPort,
        'kind': desc.kind,
        'model': desc.model,
        'voices': desc.voices,
        'tokens': desc.tokens,
        'lexicon': lexiconPath,
      },
      onError: events.sendPort,
      onExit: events.sendPort,
      debugName: 'NORYX-TTS',
    );
    await _ready!.future.timeout(const Duration(seconds: 25));
  }

  Future<void> unload() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    final cmd = _commands;
    _commands = null;
    _loadedKey = null;
    if (cmd != null) {
      try { cmd.send('stop'); } catch (_) {}
    }
    final iso = _isolate;
    _isolate = null;
    if (iso != null) {
      iso.kill(priority: Isolate.immediate);
    }
    await _eventSub?.cancel();
    _eventSub = null;
    _events?.close();
    _events = null;
    if (!(_pendingSynth?.isCompleted ?? true)) {
      _pendingSynth!.completeError(StateError('TTS unloaded.'));
    }
    _pendingSynth = null;
    _ready = null;
  }
}

Future<void> _ttsWorkerMain(Map<String, Object?> args) async {
  final events = args['events'] as SendPort;
  final commands = ReceivePort();
  sherpa.OfflineTts? tts;
  try {
    await sherpa.initBindingsAsync();
    final kind = args['kind']! as String;
    final modelConfig = kind == 'kokoro'
        ? sherpa.OfflineTtsModelConfig(
            kokoro: sherpa.OfflineTtsKokoroModelConfig(
              model: args['model']! as String,
              voices: args['voices']! as String,
              tokens: args['tokens']! as String,
              lexicon: args['lexicon']! as String,
            ),
            numThreads: 4,
            provider: 'cpu',
          )
        : sherpa.OfflineTtsModelConfig(
            vits: sherpa.OfflineTtsVitsModelConfig(
              model: args['model']! as String,
              tokens: args['tokens']! as String,
              lexicon: args['lexicon']! as String,
            ),
            numThreads: 4,
            provider: 'cpu',
          );
    tts = sherpa.OfflineTts(sherpa.OfflineTtsConfig(model: modelConfig));
    events.send({'type': 'ready', 'commandPort': commands.sendPort});

    await for (final msg in commands) {
      if (msg == 'stop') break;
      if (msg is! Map || msg['type'] != 'synth') continue;
      final text = (msg['text'] as String?) ?? '';
      final speed = (msg['speed'] as num?)?.toDouble() ?? 1.02;
      try {
        final generated = tts.generate(text: text, sid: 0, speed: speed);
        final src = generated.samples;
        final pcm = Uint8List(src.length * 2);
        final bd = ByteData.sublistView(pcm);
        for (var i = 0; i < src.length; i++) {
          final clamped = src[i].clamp(-1.0, 1.0);
          bd.setInt16(i * 2, (clamped * 32767.0).round(), Endian.little);
        }
        events.send({
          'type': 'audio',
          'pcm16': pcm,
          'sampleRate': generated.sampleRate,
        });
      } catch (e) {
        events.send({'type': 'error', 'message': '$e'});
      }
    }
  } catch (e) {
    events.send({'type': 'error', 'message': '$e'});
  } finally {
    try { tts?.free(); } catch (_) {}
    commands.close();
  }
}

/// Real offline TTS service for NORYX Mobile.
///
/// Primary: warm sherpa-onnx 2.0.4 neural TTS (**Kokoro v0.19** and **Piper/VITS**)
/// using 4 CPU threads + bundled `assets/tts/lexicon-en-us.txt` + 60s idle unload.
///
/// Fallback: strictly offline Android `TextToSpeech` (`!isNetworkConnectionRequired`
/// voices ONLY — never cloud/network voices).
class NoryxTtsService {
  NoryxTtsService._();
  static final instance = NoryxTtsService._();

  static const String _lexiconAsset = 'assets/tts/lexicon-en-us.txt';
  static const int _lexiconSchemaVersion = 2;

  final AndroidBridge _bridge = AndroidBridge();
  final _WarmTtsWorker _worker = _WarmTtsWorker();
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

  /// Cleans markdown, URLs, numeric debug scores, and symbols so speech sounds
  /// warm and natural rather than reading diagnostic punctuation aloud.
  static String prepareForSpeech(String raw) {
    var text = raw.trim();
    if (text.isEmpty) return '';
    text = text
        .replaceAll(RegExp(r'https?://\S+'), 'link')
        // Strip numeric diagnostic tags like (0.24) or (0.46s < 0.55s)
        .replaceAll(RegExp(r'\s*\(\s*\d+(?:\.\d+)?s?(?:\s*[<>=]+\s*\d+(?:\.\d+)?s?)?\s*\)'), '')
        .replaceAll(RegExp(r'[*_`#>\[\]]+'), ' ')
        .replaceAll('·', ', ')
        .replaceAll('→', ' to ')
        .replaceAll('%', ' percent ')
        .replaceAll('"', '')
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

  Future<void> releaseIdleModels() => _worker.unload();

  Future<TtsSpeakResult> speak(String rawText, {double speed = 1.02}) async {
    final text = prepareForSpeech(rawText);
    if (text.isEmpty) {
      return const TtsSpeakResult(spoken: false, engineLabel: 'Empty');
    }
    isSpeaking.value = true;
    lastError.value = null;
    try {
      final hasDevanagari = _containsDevanagari(text);
      String? neuralError;

      // 1. Try warm sherpa-onnx neural TTS (Kokoro or Piper) with lexicon-en-us.txt
      if (!hasDevanagari) {
        final desc = await _findTtsModel();
        if (desc != null) {
          try {
            final lexiconPath = await _ensureLexiconPath();
            final audio = await _worker.synthesize(
              desc: desc,
              lexiconPath: lexiconPath,
              text: text,
              speed: speed,
            );
            if (audio.pcm16.isNotEmpty && audio.sampleRate > 0) {
              final label = desc.kind == 'kokoro' ? 'Kokoro Neural' : 'Piper Neural';
              activeEngineLabel.value = label;
              await _bridge
                  .playPcm16(pcm16: audio.pcm16, sampleRate: audio.sampleRate)
                  .timeout(const Duration(seconds: 28));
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
