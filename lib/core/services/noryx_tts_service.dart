import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../models/noryx_state.dart';
import 'android_bridge.dart';
import 'local_runtime_preferences.dart';

enum NoryxChimeKind { wake, done, error }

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

/// Curated English-only voices available inside Kokoro v1.0 INT8 (`voices.bin`).
class KokoroVoiceOption {
  const KokoroVoiceOption({
    required this.sid,
    required this.id,
    required this.label,
    required this.shortLabel,
  });

  final int sid;
  final String id;
  final String label;
  final String shortLabel;
}

const List<KokoroVoiceOption> kKokoroVoiceOptions = [
  KokoroVoiceOption(sid: 3, id: 'af_heart', label: 'Heart (US, natural)', shortLabel: 'Heart'),
  KokoroVoiceOption(sid: 2, id: 'af_bella', label: 'Bella (US, warm)', shortLabel: 'Bella'),
  KokoroVoiceOption(sid: 9, id: 'af_sarah', label: 'Sarah (US, clear)', shortLabel: 'Sarah'),
  KokoroVoiceOption(sid: 16, id: 'am_michael', label: 'Michael (US, calm)', shortLabel: 'Michael'),
  KokoroVoiceOption(sid: 26, id: 'bm_george', label: 'George (UK, crisp)', shortLabel: 'George'),
];

class _TtsModelDescriptor {
  const _TtsModelDescriptor({
    required this.kind,
    required this.id,
    required this.model,
    required this.tokens,
    this.voices = '',
    this.dataDir = '',
    this.lexiconPath = '',
    this.isKokoroV1 = false,
  });

  /// 'kokoro' or 'vits'
  final String kind;
  final String id;
  final String model;
  final String tokens;
  final String voices;
  final String dataDir;
  final String lexiconPath;
  final bool isKokoroV1;

  String get cacheKey => '$kind|$id|$model|$tokens|$voices|$dataDir|$lexiconPath';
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
  Completer<void>? _exited;
  Completer<({Uint8List pcm16, int sampleRate})>? _pendingSynth;
  String? _loadedKey;
  Timer? _idleTimer;
  static const Duration _idleUnloadAfter = Duration(seconds: 35);

  bool get isLoaded => _isolate != null && _commands != null;

  Future<({Uint8List pcm16, int sampleRate})> synthesize({
    required _TtsModelDescriptor desc,
    required String lexiconPath,
    required String text,
    required double speed,
    required int sid,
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
    cmd.send({'type': 'synth', 'text': text, 'speed': speed, 'sid': sid});
    try {
      return await completer.future.timeout(const Duration(seconds: 35));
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
    _exited = Completer<void>();
    _eventSub = events.listen((msg) {
      if (msg == null) {
        if (!(_exited?.isCompleted ?? true)) _exited!.complete();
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
        'dataDir': desc.dataDir,
        'lexicon': lexiconPath,
      },
      onError: events.sendPort,
      onExit: events.sendPort,
      debugName: 'NORYX-TTS',
    );
    await _ready!.future.timeout(const Duration(seconds: 30));
  }

  Future<void> unload() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    final cmd = _commands;
    final iso = _isolate;
    final exited = _exited;
    _commands = null;
    _loadedKey = null;
    _isolate = null;
    if (iso != null) {
      if (cmd != null) {
        try { cmd.send('stop'); } catch (_) {}
      }
      if (exited != null && !exited.isCompleted) {
        try {
          await exited.future.timeout(const Duration(seconds: 4));
        } on TimeoutException {
          iso.kill(priority: Isolate.immediate);
          try {
            await exited.future.timeout(const Duration(seconds: 2));
          } catch (_) {}
        }
      }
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
    _exited = null;
  }
}

Future<void> _ttsWorkerMain(Map<String, Object?> args) async {
  final events = args['events'] as SendPort;
  final commands = ReceivePort();
  sherpa.OfflineTts? tts;
  try {
    await sherpa.initBindingsAsync();
    final kind = args['kind']! as String;
    final dataDir = (args['dataDir'] as String?) ?? '';
    final modelConfig = kind == 'kokoro'
        ? sherpa.OfflineTtsModelConfig(
            kokoro: sherpa.OfflineTtsKokoroModelConfig(
              model: args['model']! as String,
              voices: args['voices']! as String,
              tokens: args['tokens']! as String,
              dataDir: dataDir,
              lexicon: args['lexicon']! as String,
            ),
            numThreads: 3,
            provider: 'cpu',
          )
        : sherpa.OfflineTtsModelConfig(
            vits: sherpa.OfflineTtsVitsModelConfig(
              model: args['model']! as String,
              tokens: args['tokens']! as String,
              dataDir: dataDir,
              lexicon: args['lexicon']! as String,
            ),
            numThreads: 3,
            provider: 'cpu',
          );
    tts = sherpa.OfflineTts(sherpa.OfflineTtsConfig(model: modelConfig));
    events.send({'type': 'ready', 'commandPort': commands.sendPort});

    await for (final msg in commands) {
      if (msg == 'stop') break;
      if (msg is! Map || msg['type'] != 'synth') continue;
      final text = (msg['text'] as String?) ?? '';
      final speed = (msg['speed'] as num?)?.toDouble() ?? NoryxTtsService.defaultSpeechSpeed;
      final sid = (msg['sid'] as num?)?.toInt() ?? 0;
      try {
        final generated = tts.generate(text: text, sid: sid, speed: speed);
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

/// Real offline English TTS service for NORYX Mobile.
///
/// Primary (default): warm sherpa-onnx 2.0.4 **Kokoro v1.0 INT8** (`af_heart`,
/// sid=3, speed=1.08, `espeak-ng-data` + pack `lexicon-us-en.txt`) with 3 CPU
/// threads, tight sentence-chunked overlapped synthesis/playback, and 180s idle
/// unload so follow-up replies sound natural and start quickly.
///
/// Opt-in fast mode / fallback: strictly offline Android `TextToSpeech`
/// (`!isNetworkConnectionRequired` voices ONLY — never cloud/network voices).
class NoryxTtsService {
  NoryxTtsService._();
  static final instance = NoryxTtsService._();

  static const String _lexiconAsset = 'assets/tts/lexicon-en-us.txt';
  static const int _lexiconSchemaVersion = 2;
  static const int defaultKokoroSpeakerId = LocalRuntimePreferences.defaultKokoroSpeakerId;
  static const double defaultSpeechSpeed = 1.08;

  final AndroidBridge _bridge = AndroidBridge();
  final _WarmTtsWorker _worker = _WarmTtsWorker();
  final ValueNotifier<bool> voiceRepliesEnabled = ValueNotifier<bool>(true);
  final ValueNotifier<bool> chimeOnlyReplies = ValueNotifier<bool>(true);
  final ValueNotifier<bool> useOfflineDeviceFallback = ValueNotifier<bool>(true);
  final ValueNotifier<bool> fastDeviceTts = ValueNotifier<bool>(false);
  final ValueNotifier<int> kokoroSpeakerId = ValueNotifier<int>(defaultKokoroSpeakerId);
  final ValueNotifier<int> lastSynthMs = ValueNotifier<int>(0);
  final ValueNotifier<String> activeEngineLabel = ValueNotifier<String>('Ready (offline)');
  final ValueNotifier<String?> lastError = ValueNotifier<String?>(null);
  final ValueNotifier<bool> isSpeaking = ValueNotifier<bool>(false);

  String? _cachedLexiconPath;
  bool _voicePrefLoaded = false;
  int _speakGeneration = 0;

  static KokoroVoiceOption voiceOptionForSid(int sid) =>
      kKokoroVoiceOptions.where((v) => v.sid == sid).firstOrNull ??
      kKokoroVoiceOptions.first;

  Future<void> loadVoicePreferences() async {
    if (_voicePrefLoaded) return;
    _voicePrefLoaded = true;
    try {
      kokoroSpeakerId.value = await LocalRuntimePreferences.instance.readKokoroSpeakerId();
    } catch (_) {
      kokoroSpeakerId.value = defaultKokoroSpeakerId;
    }
    try {
      fastDeviceTts.value = await LocalRuntimePreferences.instance.readFastDeviceTts();
    } catch (_) {
      fastDeviceTts.value = false;
    }
    try {
      chimeOnlyReplies.value = await LocalRuntimePreferences.instance.readChimeOnlyReplies();
    } catch (_) {
      chimeOnlyReplies.value = true;
    }
  }

  Future<void> setChimeOnlyReplies(bool enabled) async {
    chimeOnlyReplies.value = enabled;
    _voicePrefLoaded = true;
    await LocalRuntimePreferences.instance.saveChimeOnlyReplies(enabled);
  }

  /// Builds a crisp, pop-free 16 kHz PCM16 notification chime for instant cues.
  @visibleForTesting
  static Uint8List buildChimePcm16(
    NoryxChimeKind kind, {
    int sampleRate = 16000,
  }) {
    final notes = switch (kind) {
      NoryxChimeKind.wake => const [(587.33, 50, 0.28), (880.0, 65, 0.30)],
      NoryxChimeKind.done => const [(880.0, 55, 0.30), (1318.51, 85, 0.32)],
      NoryxChimeKind.error => const [(392.0, 75, 0.26), (311.13, 95, 0.26)],
    };
    const gapMs = 20;
    final totalSamples = notes.fold<int>(
          0,
          (sum, n) => sum + ((sampleRate * n.$2) ~/ 1000),
        ) +
        ((sampleRate * gapMs) ~/ 1000) * (notes.length - 1);
    final pcm = Uint8List(totalSamples * 2);
    final bd = ByteData.sublistView(pcm);
    var cursor = 0;
    for (var idx = 0; idx < notes.length; idx++) {
      final (freq, durMs, amp) = notes[idx];
      final count = (sampleRate * durMs) ~/ 1000;
      final fade = math.max(1, (sampleRate * 8) ~/ 1000);
      for (var i = 0; i < count && cursor < totalSamples; i++, cursor++) {
        var env = 1.0;
        if (i < fade) {
          env = i / fade;
        } else if (i >= count - fade) {
          env = (count - 1 - i) / fade;
        }
        final sample = math.sin(2.0 * math.pi * freq * i / sampleRate) * amp * env;
        bd.setInt16(cursor * 2, (sample.clamp(-1.0, 1.0) * 32767.0).round(), Endian.little);
      }
      if (idx < notes.length - 1) {
        cursor += (sampleRate * gapMs) ~/ 1000;
      }
    }
    return pcm;
  }

  Future<void> playChime(NoryxChimeKind kind) async {
    if (!voiceRepliesEnabled.value) return;
    final pcm = buildChimePcm16(kind);
    isSpeaking.value = true;
    activeEngineLabel.value = 'Instant Chime';
    try {
      await _bridge
          .playPcm16(pcm16: pcm, sampleRate: 16000)
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      // Best-effort feedback cue; never block or fail command execution.
    } finally {
      isSpeaking.value = false;
    }
  }

  Future<void> setKokoroVoice(int sid) async {
    final safe = LocalRuntimePreferences.validKokoroSpeakerIds.contains(sid)
        ? sid
        : defaultKokoroSpeakerId;
    kokoroSpeakerId.value = safe;
    _voicePrefLoaded = true;
    await LocalRuntimePreferences.instance.saveKokoroSpeakerId(safe);
  }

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
      final espeakDir = Directory(p.join(dir.path, 'espeak-ng-data'));
      final dataDir = await espeakDir.exists() ? espeakDir.path : '';
      // Prefer the pack's own lexicon-us-en.txt so Kokoro v1.0 Misaki phonemes
      // match tokens.txt (never mix v0.19 `||` lexicon into v1.0).
      final packLexUs = files.where((f) => p.basename(f.path) == 'lexicon-us-en.txt').firstOrNull;
      final packLexAlt = files.where((f) => p.basename(f.path) == 'lexicon.txt').firstOrNull;
      final lexiconPath = packLexUs?.path ?? packLexAlt?.path ?? '';
      final id = p.basename(dir.path);
      if (voices != null || id.toLowerCase().contains('kokoro')) {
        if (voices != null) {
          final voicesBytes = await voices.length();
          final isV1 = id.toLowerCase().contains('kokoro-v1') || voicesBytes >= 20000000;
          return _TtsModelDescriptor(
            kind: 'kokoro',
            id: id,
            model: model.path,
            tokens: tokens.path,
            voices: voices.path,
            dataDir: dataDir,
            lexiconPath: lexiconPath,
            isKokoroV1: isV1,
          );
        }
        continue;
      }
      return _TtsModelDescriptor(
        kind: 'vits',
        id: id,
        model: model.path,
        tokens: tokens.path,
        dataDir: dataDir,
        lexiconPath: lexiconPath,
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
        .replaceAll('—', ', ')
        .replaceAll('–', ', ')
        .replaceAll('…', '. ')
        .replaceAll(RegExp(r'\.{3,}'), '. ')
        .replaceAll('·', ', ')
        .replaceAll('→', ' to ')
        .replaceAll('%', ' percent ')
        .replaceAll('"', '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (text.length > 420) {
      final cut = text.lastIndexOf('.', 400);
      text = cut > 80 ? text.substring(0, cut + 1) : '${text.substring(0, 400)}.';
    }
    return text;
  }

  /// Splits speech text into natural sentence chunks so sentence 1 starts
  /// playing while sentence 2 synthesizes in parallel in the warm TTS isolate.
  @visibleForTesting
  static List<String> splitIntoSpeechChunks(
    String cleaned, {
    int maxChunkChars = 90,
    int minChunkChars = 16,
  }) {
    final text = cleaned.trim();
    if (text.isEmpty) return const [];
    final rawSentences = text
        .split(RegExp(r'(?<=[.!?])\s+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (rawSentences.isEmpty) return [text];

    // Soft-split overly long sentences on commas/semicolons so first chunk stays fast.
    final pieces = <String>[];
    for (final s in rawSentences) {
      if (s.length <= maxChunkChars) {
        pieces.add(s);
        continue;
      }
      var remaining = s;
      while (remaining.length > maxChunkChars) {
        final searchWindow = remaining.substring(0, maxChunkChars);
        var splitAt = searchWindow.lastIndexOf('; ');
        if (splitAt < minChunkChars) splitAt = searchWindow.lastIndexOf(', ');
        if (splitAt < minChunkChars) splitAt = searchWindow.lastIndexOf(' ');
        if (splitAt <= 0) break;
        pieces.add(remaining.substring(0, splitAt + 1).trim());
        remaining = remaining.substring(splitAt + 1).trim();
      }
      if (remaining.isNotEmpty) pieces.add(remaining);
    }

    // Merge tiny adjacent fragments so prosody never sounds choppy.
    final merged = <String>[];
    for (final piece in pieces) {
      if (merged.isNotEmpty &&
          (merged.last.length < minChunkChars || piece.length < 18) &&
          merged.last.length + 1 + piece.length <= maxChunkChars) {
        merged[merged.length - 1] = '${merged.last} $piece';
      } else {
        merged.add(piece);
      }
    }
    return merged;
  }

  static bool _containsDevanagari(String text) =>
      RegExp(r'[\u0900-\u097F]').hasMatch(text);

  Future<void> releaseIdleModels() => _worker.unload();

  Future<TtsSpeakResult> speak(String rawText, {double? speed}) async {
    final text = prepareForSpeech(rawText);
    if (text.isEmpty) {
      return const TtsSpeakResult(spoken: false, engineLabel: 'Empty');
    }
    final useSpeed = speed ?? defaultSpeechSpeed;
    final gen = ++_speakGeneration;
    final speakWatch = Stopwatch()..start();
    isSpeaking.value = true;
    lastError.value = null;
    try {
      await loadVoicePreferences();
      final preferFastDevice = await LocalRuntimePreferences.instance
          .readFastDeviceTts()
          .catchError((_) => fastDeviceTts.value);
      fastDeviceTts.value = preferFastDevice;
      final hasDevanagari = _containsDevanagari(text);
      String? neuralError;
      var triedDeviceTts = false;

      Future<TtsSpeakResult?> tryOfflineDeviceTts() async {
        if (!useOfflineDeviceFallback.value) return null;
        triedDeviceTts = true;
        try {
          final ok = await _bridge
              .speakOfflineSystemTts(
                text: text,
                langTag: hasDevanagari ? 'hi-IN' : 'en-US',
                speed: useSpeed,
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
        return null;
      }

      // 1. Fast Offline Device Voice default: strictly offline Android TextToSpeech
      //    (!isNetworkConnectionRequired ONLY) so replies begin in ~0.15-0.3s.
      if (preferFastDevice) {
        final fastResult = await tryOfflineDeviceTts();
        if (fastResult != null) return fastResult;
        if (gen != _speakGeneration) {
          return const TtsSpeakResult(spoken: false, engineLabel: 'Cancelled');
        }
      }

      // 2. Studio quality mode (or fallback if device offline TTS fails):
      //    warm sherpa-onnx neural TTS (Kokoro v1.0 English-only, numThreads=2).
      if (!hasDevanagari) {
        final desc = await _findTtsModel();
        if (desc != null) {
          try {
            final lexiconPath = desc.lexiconPath.isNotEmpty
                ? desc.lexiconPath
                : await _ensureLexiconPath();
            final sid = desc.isKokoroV1 ? kokoroSpeakerId.value : 0;
            final label = desc.kind == 'kokoro'
                ? (desc.isKokoroV1
                    ? 'Kokoro v1.0 (${voiceOptionForSid(sid).shortLabel})'
                    : 'Kokoro Neural')
                : 'Piper Neural';
            final chunks = splitIntoSpeechChunks(text);
            if (chunks.isEmpty) {
              return const TtsSpeakResult(spoken: false, engineLabel: 'Empty');
            }

            // Start chunk 0 synthesis immediately; overlap chunk i+1 synth with chunk i playback.
            var currentAudio = await _worker.synthesize(
              desc: desc,
              lexiconPath: lexiconPath,
              text: chunks.first,
              speed: useSpeed,
              sid: sid,
            );
            var playedAny = false;
            for (var i = 0; i < chunks.length; i++) {
              if (gen != _speakGeneration) {
                return TtsSpeakResult(spoken: playedAny, engineLabel: label);
              }
              if (currentAudio.pcm16.isEmpty || currentAudio.sampleRate <= 0) {
                if (!playedAny) {
                  neuralError = 'Neural TTS (${desc.id}) returned empty audio.';
                }
                break;
              }
              activeEngineLabel.value = label;
              Future<({Uint8List pcm16, int sampleRate})>? nextFuture;
              if (i + 1 < chunks.length) {
                nextFuture = _worker
                    .synthesize(
                      desc: desc,
                      lexiconPath: lexiconPath,
                      text: chunks[i + 1],
                      speed: useSpeed,
                      sid: sid,
                    )
                    .catchError((_) => (pcm16: Uint8List(0), sampleRate: 0));
              }
              await _bridge
                  .playPcm16(pcm16: currentAudio.pcm16, sampleRate: currentAudio.sampleRate)
                  .timeout(const Duration(seconds: 28));
              playedAny = true;
              if (gen != _speakGeneration) {
                return TtsSpeakResult(spoken: true, engineLabel: label);
              }
              if (nextFuture != null) {
                currentAudio = await nextFuture;
              }
            }
            if (playedAny) {
              unawaited(_bridge.logVoiceDiag('tts engine=$label ok=true ms=${speakWatch.elapsedMilliseconds}'));
              return TtsSpeakResult(spoken: true, engineLabel: label);
            }
            neuralError ??= 'Neural TTS (${desc.id}) returned empty audio.';
          } catch (e) {
            neuralError = 'Neural TTS (${desc.id}) failed: $e';
            unawaited(_bridge.logVoiceDiag('tts engine=kokoro ok=false err=${e.runtimeType}'));
          }
        }
      }

      if (gen != _speakGeneration) {
        return const TtsSpeakResult(spoken: false, engineLabel: 'Cancelled');
      }

      // 3. Strictly offline Android TextToSpeech fallback when Studio mode fails
      //    (!isNetworkConnectionRequired ONLY).
      if (!triedDeviceTts) {
        final rawErr = (neuralError ?? 'none').replaceAll('\n', ' ');
        final shortErr = rawErr.length > 80 ? rawErr.substring(0, 80) : rawErr;
        unawaited(_bridge.logVoiceDiag('tts fallback=device_offline neuralErr=$shortErr'));
        final fallbackResult = await tryOfflineDeviceTts();
        if (fallbackResult != null) return fallbackResult;
      }

      final msg = neuralError ?? 'No offline TTS voice available. Restore Kokoro v1.0 in Model Manager.';
      lastError.value = msg;
      activeEngineLabel.value = 'Voice unavailable';
      return TtsSpeakResult(spoken: false, engineLabel: 'Unavailable', error: msg);
    } finally {
      speakWatch.stop();
      if (gen == _speakGeneration) {
        lastSynthMs.value = speakWatch.elapsedMilliseconds;
        isSpeaking.value = false;
      }
    }
  }

  Future<void> stop() async {
    _speakGeneration++;
    isSpeaking.value = false;
    try { await _bridge.stopPcm(); } catch (_) {}
    try { await _bridge.stopOfflineSystemTts(); } catch (_) {}
  }
}
