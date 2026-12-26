import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../models/noryx_model_response.dart';
import '../models/noryx_state.dart';
import '../models/voice_audio_frame.dart';
import '../../features/holo/noryx_holo_controller.dart';
import 'action_router.dart';
import 'action_security_service.dart';
import 'android_bridge.dart';
import 'gemini_service.dart';
import 'local_llm_service.dart';
import 'local_runtime_preferences.dart';
import 'model_store.dart';
import 'noryx_intent_executor.dart';
import 'noryx_tts_service.dart';
import 'owner_voice_service.dart';
import 'pcm16_decoder.dart';
import 'sherpa_kws_worker.dart';

/// Explicit microphone arming lifecycle for Home UI and error recovery.
enum VoiceArmState { disarmed, arming, live, stopping, error }

class PendingVoiceCall {
  const PendingVoiceCall({
    required this.request,
    required this.selected,
    required this.directCallEligible,
  });

  final PendingCallConfirmation request;
  final ContactMatch selected;
  final bool directCallEligible;
}

/// Numeric-only Dart voice/KWS diagnostic counters (never holds audio or text).
class VoiceDiagSnapshot {
  const VoiceDiagSnapshot({
    required this.framesReceived,
    required this.framesFedToKws,
    required this.framesDroppedBusy,
    required this.framesProcessedByKws,
    required this.wakeHits,
    required this.pendingFrames,
    required this.lifecycleState,
    required this.armed,
    required this.capturingCmd,
    required this.processingTurn,
    required this.lastRms,
  });

  const VoiceDiagSnapshot.empty()
      : framesReceived = 0,
        framesFedToKws = 0,
        framesDroppedBusy = 0,
        framesProcessedByKws = 0,
        wakeHits = 0,
        pendingFrames = 0,
        lifecycleState = 'unknown',
        armed = false,
        capturingCmd = false,
        processingTurn = false,
        lastRms = 0.0;

  final int framesReceived;
  final int framesFedToKws;
  final int framesDroppedBusy;
  final int framesProcessedByKws;
  final int wakeHits;
  final int pendingFrames;
  final String lifecycleState;
  final bool armed;
  final bool capturingCmd;
  final bool processingTurn;
  final double lastRms;
}

/// Descriptor for any supported offline ASR pack in `sherpa-onnx 2.0.4`.
class _AsrDescriptor {
  const _AsrDescriptor({
    required this.kind,
    required this.id,
    required this.encoder,
    this.decoder = '',
    required this.tokens,
    this.model = '',
  });

  /// 'moonshine', 'sensevoice', or 'whisper'
  final String kind;
  final String id;
  final String encoder;
  final String decoder;
  final String tokens;
  final String model;

  String cacheKey({required String languageHint, required String vadPath}) =>
      '$kind|$id|$encoder|$decoder|$model|$tokens|$languageHint|$vadPath';
}

/// Reusable isolate holding a loaded offline ASR recognizer (Moonshine Tiny,
/// SenseVoice INT8, or Whisper Tiny/Base) plus optional Silero VAD speech
/// stripping, with bounded 45 s idle auto-unload.
class _WarmAsrWorker {
  Isolate? _isolate;
  SendPort? _commands;
  ReceivePort? _events;
  StreamSubscription<Object?>? _eventSub;
  Completer<void>? _ready;
  Completer<void>? _exited;
  Completer<String>? _pendingDecode;
  String? _loadedKey;
  Timer? _idleTimer;
  static const Duration _idleUnloadAfter = Duration(seconds: 20);

  bool get isLoaded => _isolate != null && _commands != null;

  Future<String> transcribe({
    required _AsrDescriptor descriptor,
    required String languageHint,
    required String vadPath,
    required Float32List samples,
  }) async {
    _idleTimer?.cancel();
    final key = descriptor.cacheKey(languageHint: languageHint, vadPath: vadPath);
    if (_loadedKey != key || !isLoaded) {
      await unload();
      await _spawn(
        descriptor: descriptor,
        languageHint: languageHint,
        vadPath: vadPath,
        key: key,
      );
    }
    final cmd = _commands;
    if (cmd == null) {
      throw StateError('ASR worker failed to initialize.');
    }
    final completer = Completer<String>();
    _pendingDecode = completer;
    cmd.send({'type': 'decode', 'samples': samples});
    try {
      return await completer.future.timeout(const Duration(seconds: 35));
    } finally {
      _pendingDecode = null;
      _idleTimer?.cancel();
      _idleTimer = Timer(_idleUnloadAfter, () {
        unawaited(unload());
      });
    }
  }

  Future<void> _spawn({
    required _AsrDescriptor descriptor,
    required String languageHint,
    required String vadPath,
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
          _ready!.completeError(StateError('ASR isolate exited unexpectedly.'));
        }
        if (!(_pendingDecode?.isCompleted ?? true)) {
          _pendingDecode!.completeError(StateError('ASR isolate exited during transcription.'));
        }
        return;
      }
      if (msg is List && msg.length >= 2) {
        final err = StateError('ASR isolate error: ${msg.join(' ')}');
        if (!(_ready?.isCompleted ?? true)) {
          _ready!.completeError(err);
        } else if (!(_pendingDecode?.isCompleted ?? true)) {
          _pendingDecode!.completeError(err);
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
        case 'result':
          if (!(_pendingDecode?.isCompleted ?? true)) {
            _pendingDecode!.complete('${msg['text'] ?? ''}');
          }
          break;
        case 'error':
          final err = StateError('${msg['message'] ?? 'ASR error'}');
          if (!(_ready?.isCompleted ?? true)) {
            _ready!.completeError(err);
          } else if (!(_pendingDecode?.isCompleted ?? true)) {
            _pendingDecode!.completeError(err);
          }
          break;
      }
    });
    _isolate = await Isolate.spawn<Map<String, Object?>>(
      _asrWorkerMain,
      {
        'events': events.sendPort,
        'kind': descriptor.kind,
        'encoder': descriptor.encoder,
        'decoder': descriptor.decoder,
        'model': descriptor.model,
        'tokens': descriptor.tokens,
        'language': languageHint,
        'vadPath': vadPath,
      },
      onError: events.sendPort,
      onExit: events.sendPort,
      debugName: 'NORYX-ASR',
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
      // Wait for graceful shutdown so finally { vad?.free(); recognizer?.free(); }
      // always frees native ONNX C++ heap instead of leaking ~300 MB per cycle.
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
    if (!(_pendingDecode?.isCompleted ?? true)) {
      _pendingDecode!.completeError(StateError('ASR unloaded.'));
    }
    _pendingDecode = null;
    _ready = null;
    _exited = null;
  }
}

Future<void> _asrWorkerMain(Map<String, Object?> args) async {
  final events = args['events'] as SendPort;
  final commands = ReceivePort();
  sherpa.OfflineRecognizer? recognizer;
  sherpa.VoiceActivityDetector? vad;
  try {
    await sherpa.initBindingsAsync();
    final kind = args['kind']! as String;
    final tokens = args['tokens']! as String;
    final language = (args['language'] as String?) ?? '';
    final vadPath = (args['vadPath'] as String?) ?? '';

    final sherpa.OfflineModelConfig modelConfig;
    if (kind == 'moonshine') {
      modelConfig = sherpa.OfflineModelConfig(
        moonshine: sherpa.OfflineMoonshineModelConfig(
          encoder: args['encoder']! as String,
          mergedDecoder: args['decoder']! as String,
        ),
        tokens: tokens,
        numThreads: 2,
        provider: 'cpu',
      );
    } else if (kind == 'sensevoice') {
      modelConfig = sherpa.OfflineModelConfig(
        senseVoice: sherpa.OfflineSenseVoiceModelConfig(
          model: args['model']! as String,
          language: language.isEmpty ? 'auto' : language,
          useInverseTextNormalization: true,
        ),
        tokens: tokens,
        modelType: 'sense_voice',
        numThreads: 2,
        provider: 'cpu',
      );
    } else {
      modelConfig = sherpa.OfflineModelConfig(
        whisper: sherpa.OfflineWhisperModelConfig(
          encoder: args['encoder']! as String,
          decoder: args['decoder']! as String,
          language: language,
          task: 'transcribe',
        ),
        tokens: tokens,
        modelType: 'whisper',
        numThreads: 2,
        provider: 'cpu',
      );
    }
    recognizer = sherpa.OfflineRecognizer(sherpa.OfflineRecognizerConfig(model: modelConfig));

    if (vadPath.isNotEmpty && File(vadPath).existsSync()) {
      try {
        vad = sherpa.VoiceActivityDetector(
          config: sherpa.VadModelConfig(
            sileroVad: sherpa.SileroVadModelConfig(
              model: vadPath,
              threshold: 0.32,
              minSilenceDuration: 0.55,
              minSpeechDuration: 0.10,
              windowSize: 512,
              maxSpeechDuration: 8.0,
            ),
            sampleRate: 16000,
            numThreads: 1,
            provider: 'cpu',
            debug: false,
          ),
          bufferSizeInSeconds: 12.0,
        );
      } catch (_) {
        vad = null;
      }
    }

    events.send({'type': 'ready', 'commandPort': commands.sendPort});
    await for (final msg in commands) {
      if (msg == 'stop') break;
      if (msg is! Map || msg['type'] != 'decode') continue;
      final rawSamples = msg['samples'];
      if (rawSamples is! Float32List || rawSamples.isEmpty) {
        events.send({'type': 'result', 'text': ''});
        continue;
      }

      var decodeSamples = rawSamples;
      if (vad != null) {
        try {
          vad.reset();
          const win = 512;
          for (var offset = 0; offset + win <= rawSamples.length; offset += win) {
            vad.acceptWaveform(Float32List.sublistView(rawSamples, offset, offset + win));
          }
          vad.flush();
          final segments = <Float32List>[];
          var totalLen = 0;
          while (!vad.isEmpty()) {
            final seg = vad.front();
            vad.pop();
            if (seg.samples.isNotEmpty) {
              segments.add(seg.samples);
              totalLen += seg.samples.length;
            }
          }
          if (segments.isNotEmpty &&
              totalLen >= 2400 &&
              (rawSamples.length > 64000 || totalLen >= (rawSamples.length * 0.55))) {
            const pad = 3200; // 200 ms soft margin
            final merged = Float32List(totalLen + pad * 2);
            var cursor = pad;
            for (final s in segments) {
              merged.setRange(cursor, cursor + s.length, s);
              cursor += s.length;
            }
            decodeSamples = merged;
          }
        } catch (_) {
          // Fall back cleanly to the RMS-trimmed waveform.
        }
      }

      final stream = recognizer.createStream();
      try {
        stream.acceptWaveform(samples: decodeSamples, sampleRate: 16000);
        recognizer.decode(stream);
        events.send({'type': 'result', 'text': recognizer.getResult(stream).text.trim()});
      } catch (e) {
        events.send({'type': 'error', 'message': '$e'});
      } finally {
        stream.free();
      }
    }
  } catch (e) {
    events.send({'type': 'error', 'message': '$e'});
  } finally {
    try { vad?.free(); } catch (_) {}
    try { recognizer?.free(); } catch (_) {}
    commands.close();
  }
}

/// End-to-end user-armed local voice assistant loop:
///   STOPPED -> ARMED (tiny KWS only, Hey NORYX) ->
///   WAKE_DETECTED (lock-screen golden particle entity!) ->
///   CAPTURING_COMMAND (up to 6s, auto-stops on silence) ->
///   VERIFYING_OWNER (real WeSpeaker/3D-Speaker ONNX cosine match if enrolled) ->
///   RECOGNISING_SPEECH (warm Whisper Distil-Small EN default for accent+noise, or Moonshine Base EN fast clean w/ 45s idle unload) ->
///   EXECUTING (smart normalized ActionRouter, Quick Contacts FIRST, or local Qwen2.5 LLM) ->
///   [IF CALL: verbal "Yes / No" confirmation -> direct ACTION_CALL when permitted!] ->
///   SPEAKING (Kokoro v1.0 INT8 af_heart + espeak-ng-data + lexicon-us-en.txt, or strictly-offline Android TTS fallback) ->
///   ARMED (with echo suppression cooldown so NORYX never wakes on its own voice!).
class NoryxVoiceAssistantService {
  NoryxVoiceAssistantService._() {
    // Hard privacy invariant: shut down Gemini completely while continuous
    // wake-word listening, voice capture, or call confirmation is active.
    GeminiService.externalPrivacyLock = () =>
        isArmed.value ||
        _capturingCommand ||
        _capturingEnrollmentSample ||
        _awaitingCallReply ||
        _processingTurn ||
        pendingCall.value != null;
  }
  static final instance = NoryxVoiceAssistantService._();

  final AndroidBridge _bridge = AndroidBridge();
  final OwnerVoiceService _ownerVoice = OwnerVoiceService.instance;
  final NoryxTtsService _tts = NoryxTtsService.instance;
  final ActionRouter _router = ActionRouter();
  late final NoryxIntentExecutor _intentExecutor = NoryxIntentExecutor(
    router: _router,
    bridge: _bridge,
  );
  final _WarmAsrWorker _whisper = _WarmAsrWorker();

  /// Optional language hint for Whisper/SenseVoice (`'en'` skips Whisper's
  /// slow auto-language detection pass; set `''` for auto HI/MR/EN detection).
  final ValueNotifier<String> asrLanguageHint = ValueNotifier<String>('en');

  final ValueNotifier<AssistantHoloState> holoState =
      ValueNotifier<AssistantHoloState>(AssistantHoloState.idle);
  final ValueNotifier<bool> isArmed = ValueNotifier<bool>(false);
  final ValueNotifier<VoiceArmState> armState =
      ValueNotifier<VoiceArmState>(VoiceArmState.disarmed);
  final ValueNotifier<String> armErrorCode = ValueNotifier<String>('');
  final ValueNotifier<String> armErrorMessage = ValueNotifier<String>('');
  final ValueNotifier<KwsSensitivity> kwsSensitivity =
      ValueNotifier<KwsSensitivity>(KwsSensitivity.balanced);
  final ValueNotifier<bool> isDefaultAssistant = ValueNotifier<bool>(false);
  final ValueNotifier<bool> isCapturingPtt = ValueNotifier<bool>(false);
  final ValueNotifier<bool> overlayOpen = ValueNotifier<bool>(false);
  bool appInBackground = false;
  bool homeTabSelected = true;
  bool get isHomeInlineActive => !appInBackground && homeTabSelected;
  bool get isBusyWithTurn =>
      _capturingCommand ||
      _processingTurn ||
      _awaitingCallReply ||
      _tts.isSpeaking.value;
  final ValueNotifier<double> audioEnergy = ValueNotifier<double>(0.0);
  final ValueNotifier<String> statusText =
      ValueNotifier<String>('Stopped · microphone off');
  final ValueNotifier<String> lastTranscript = ValueNotifier<String>('');
  final ValueNotifier<String> lastReply = ValueNotifier<String>('');
  final ValueNotifier<String> lastPerfSummary = ValueNotifier<String>('');
  final ValueNotifier<PendingVoiceCall?> pendingCall = ValueNotifier<PendingVoiceCall?>(null);
  final ValueNotifier<VoiceDiagSnapshot> diagSnapshot =
      ValueNotifier<VoiceDiagSnapshot>(const VoiceDiagSnapshot.empty());

  /// When true, unverified speakers are rejected whenever an owner profile is enrolled.
  bool requireOwnerVoice = true;

  SherpaKwsWorker? _kwsWorker;
  KwsModelPackLease? _kwsLease;
  StreamSubscription<Object?>? _audioSub;
  StreamSubscription<String>? _kwsSub;
  StreamSubscription<Object?>? _wakeEventsSub;
  VoidCallback? _onOpenWakeOverlay;
  String? _activeCaptureId;
  Future<void>? _activeStopFuture;
  Completer<void>? _armCapturingCompleter;
  Completer<void>? _armFirstFrameCompleter;
  Completer<void>? _stopAckCompleter;
  String? _stopAckCaptureId;
  double _ambientRmsEma = 0.0;
  final List<DateTime> _overflowTimestamps = [];
  bool _turnStartedInBg = false;
  int _turnGeneration = 0;

  bool _capturingCommand = false;
  bool _capturingEnrollmentSample = false;
  void Function(Float32List samples)? _activeSampleCallback;
  bool _awaitingCallReply = false;
  DateTime? _suppressKwsUntil;
  DateTime? _lastTempCaptureStoppedAt;
  final List<double> _cmdBuffer = [];
  DateTime? _cmdStartedAt;
  DateTime? _lastSpeechAt;
  bool _heardSpeechInCmd = false;
  bool _processingTurn = false;
  int _armedFrameCount = 0;
  int _framesReceived = 0;
  int _framesFedToKws = 0;
  int _framesDroppedBusy = 0;
  int _lastProcessedByKws = 0;
  int _lastWakeHits = 0;
  int _quietFramesCount = 0;
  bool _kwsGatePaused = false;
  bool _wakeSegActive = false;
  int _wakeSegVoicedStreak = 0;
  final List<double> _wakeSegBuffer = [];
  DateTime? _wakeSegStartedAt;
  DateTime? _wakeSegLastSpeechAt;
  double _lastRms = 0.0;
  Timer? _diagTimer;
  final List<double> _preRollBuffer = [];
  static const int _preRollMaxSamples = 4800; // ~300 ms at 16 kHz for one-breath "Hey Jarvis, ..."
  static const double _kwsSilenceGateRms = 0.0045;
  static const int _kwsSilenceFramesBeforePause = 8; // 800 ms quiet before skipping neural KWS
  static const int _wakeSegSilenceMs = 650;
  static const int _wakeSegMaxMs = 5500;
  static const int _wakeSegMinSamples = 6400; // 400 ms min utterance for Whisper wake check
  static const int _wakeSegMaxSamples = _sampleRate * 6;

  static final RegExp _jarvisWakeRegex = RegExp(
    r'\b(?:jarvis|jervis|jarwis|charvis|jarves|jarvas|jarvish|jarviz|darvis|garvis|marvis|tarvis|harvis|javis|jar\s+is|jar\s+this|noryx|norix)\b',
    caseSensitive: false,
  );

  static const int _sampleRate = 16000;
  static const int _maxCmdSamples = _sampleRate * 8;
  static const double _speechRmsThreshold = 0.007;
  static const int _endpointMinSpeechMs = 500;
  static const int _endpointSilenceMs = 900;
  static const int _callConfirmSilenceMs = 650;
  static const int _postTtsSuppressMs = 1400;
  static const int _postChimeSuppressMs = 450;
  static const int _quietTurnCooldownMs = 2500;
  static const int _armConfirmTimeoutSeconds = 5;
  static const int _overflowLimitInWindow = 5;
  static const Duration _overflowWindow = Duration(seconds: 5);
  static const String _lockedActionMessage = 'Please unlock your phone to do that.';

  static const Set<String> _kSafeLockedIntents = <String>{
    'chat_local',
    'get_time',
    'get_date',
    'device_battery',
    'device_ram',
    'device_storage',
    'flashlight',
    'refuse_unsafe',
  };

  @visibleForTesting
  static bool isSafeLockedCommand(String normalizedCommand) {
    final lower = normalizedCommand.trim().toLowerCase();
    if (lower.isEmpty) return false;
    return RegExp(
      r'^(?:hi|hello|hey|yo|good\s+(?:morning|afternoon|evening)|namaste|'
      r'thanks|thank you|thx|cheers|shukriya|dhanyavad|'
      r'how are you|how r u|kaise ho|'
      r'who are you|what is your name|what\x27s your name|'
      r'what can you do|help|commands|scripts|'
      r'good night|sleep mode|night mode|'
      r'(?:what(?:\x27s| is) the time|what time(?: is it)?|tell me the time|current time|time|time kya hua|kitne baje hai)|'
      r'(?:what(?:\x27s| is) (?:the |today(?:\x27s)? )?(?:date|day)|today(?:\x27s)? (?:date|day)|what day is (?:it|today)|date|day|aaj kya date hai|aaj kaun sa din hai)|'
      r'(?:check (?:my )?(?:battery|charge)|battery(?: level| percent| percentage| status)?|how much battery)|'
      r'(?:check (?:my )?(?:ram|memory)|free ram|how much ram|ram kitna(?: free)? hai|memory status)|'
      r'(?:check (?:my )?storage|free storage|how much storage|how much space(?: is left)?|space left|storage status)|'
      r'(?:turn|switch)\s+(?:on|off)\s+(?:the\s+)?(?:torch|flashlight|flash)|(?:torch|flashlight)\s+(?:on|off))$',
    ).hasMatch(lower);
  }

  @visibleForTesting
  static bool isProtectedWhileLocked(String normalizedCommand) {
    final lower = normalizedCommand.trim().toLowerCase();
    if (lower.isEmpty) return false;
    if (isSafeLockedCommand(lower)) return false;
    return RegExp(
      r'\b(?:open|launch|start|call|phone|dial|ring|play|song|music|spinwave|'
      r'message|msg|text|sms|whatsapp|email|mail|gmail|inbox|'
      r'note|notes|remind|reminder|reminders|alarm|calendar|'
      r'setting|settings|wifi|bluetooth|airplane|hotspot|volume|brightness|mute|unmute|pause|resume|next|previous|prev|'
      r'read|screen|tap|click|scroll|swipe|type|press|back|home|'
      r'delete|remove|clear|search|find|memory|remember|document|pdf|file|contacts?)\b',
    ).hasMatch(lower);
  }

  @visibleForTesting
  static bool isAllowedLockedIntent(String intent) =>
      _kSafeLockedIntents.contains(intent.trim().toLowerCase());

  /// Matches verbal commands asking Jarvis / NORYX to close itself and stop the mic.
  @visibleForTesting
  static bool isSelfShutdownCommand(String normalizedCommand) {
    final lower = normalizedCommand.trim().toLowerCase();
    if (lower.isEmpty) return false;
    return RegExp(
      r'^(?:(?:close|shut\s*down|shutdown|stop|exit|quit|turn\s+off|kill|sleep)\s+(?:yourself|jarvis|noryx|(?:the\s+)?(?:agent|assistant|app|application|mic|microphone|listening))|'
      r'stop\s+listening|disarm|go\s+offline|go\s+to\s+sleep|bye\s+jarvis|bye\s+noryx|good\s*bye\s+jarvis)$',
    ).hasMatch(lower);
  }

  /// True if Whisper transcript contains "Jarvis" (or common accent variants).
  @visibleForTesting
  static bool hasJarvisWakePhrase(String rawTranscript) =>
      _jarvisWakeRegex.hasMatch(rawTranscript.trim());

  /// Extracts any command spoken after "Hey Jarvis" in the same breath.
  @visibleForTesting
  static String stripWakePrefixForCommand(String rawTranscript) {
    final trimmed = rawTranscript.trim();
    final match = _jarvisWakeRegex.firstMatch(trimmed);
    if (match == null) return '';
    final after = trimmed.substring(match.end).replaceFirst(RegExp(r'^[,.:;!?-\s]+'), '');
    return ActionRouter.normalizeSpokenCommand(after);
  }

  Future<void> loadKwsSensitivity() async {
    try {
      kwsSensitivity.value =
          await LocalRuntimePreferences.instance.readKwsSensitivity();
    } catch (_) {
      kwsSensitivity.value = KwsSensitivity.balanced;
    }
  }

  Future<void> setKwsSensitivity(KwsSensitivity preset) async {
    kwsSensitivity.value = preset;
    await LocalRuntimePreferences.instance.saveKwsSensitivity(preset);
    unawaited(_bridge.logVoiceDiag(
      'kws preset=${preset.name} th=${preset.keywordsThreshold} score=${preset.keywordsScore}',
    ));
  }

  Future<void> refreshDefaultAssistant() async {
    isDefaultAssistant.value = await _bridge.isDefaultAssistant();
  }

  /// Registers the single process-wide listener on `com.noryx.mobile/wake_events`
  /// so overlay cancel and VoiceInteractionService triggers still work even when
  /// the UI Activity is detached or rebuilt.
  void ensureWakeEventListener({VoidCallback? onOpenWakeOverlay}) {
    if (onOpenWakeOverlay != null) {
      _onOpenWakeOverlay = onOpenWakeOverlay;
    }
    if (_wakeEventsSub != null) return;
    _wakeEventsSub = _bridge.wakeOverlayEvents.listen((event) {
      if (event is! Map) return;
      final type = '${event['type'] ?? ''}';
      if (type == 'wake_overlay') {
        final inFg = event['inForeground'] == true;
        if (inFg && homeTabSelected) return;
        unawaited(() async {
          if (appInBackground) {
            final locked = await _bridge.isDeviceLocked();
            if (!locked) return; // Unlocked background turns use the overlay pill only.
          }
          _onOpenWakeOverlay?.call();
        }());
        return;
      }
      if (type == 'overlay_cancel') {
        unawaited(cancelActiveTurn(fromOverlayCancel: true));
        return;
      }
      if (type == 'assistant_trigger') {
        final source = '${event['source'] ?? ''}';
        unawaited(_bridge.logVoiceDiag('assistant_trigger source=$source'));
        if (source == 'vis_session') {
          unawaited(triggerManualWakeTurn(fromAssistant: true));
        } else if (source == 'vis_recreate') {
          unawaited(() async {
            final pref = await _bridge.getArmedPref();
            if (pref &&
                armState.value != VoiceArmState.live &&
                armState.value != VoiceArmState.arming &&
                armState.value != VoiceArmState.stopping) {
              try {
                await armWakeAssistant();
              } catch (e) {
                unawaited(_bridge.logVoiceDiag('vis_recreate arm failed type=${e.runtimeType}'));
              }
            }
          }());
        }
      }
    });
  }

  /// Cancels an active voice turn or TTS reply without disarming the wake mic.
  Future<void> cancelActiveTurn({bool fromOverlayCancel = false}) async {
    _turnGeneration++;
    _capturingCommand = false;
    _awaitingCallReply = false;
    _processingTurn = false;
    _turnStartedInBg = false;
    _cmdBuffer.clear();
    pendingCall.value = null;
    audioEnergy.value = 0.0;
    try { await _tts.stop(); } catch (_) {}
    if (isArmed.value) {
      holoState.value = AssistantHoloState.listening;
      statusText.value = 'Armed · say "Hey Jarvis"';
    } else {
      holoState.value = AssistantHoloState.idle;
      statusText.value = 'Stopped · microphone off';
    }
    if (fromOverlayCancel) {
      unawaited(_bridge.logVoiceDiag('overlay_cancel handled armed=${isArmed.value}'));
    }
    await dismissOverlay();
    diagSnapshot.value = _buildDiagSnapshot();
  }

  static bool _isTransientBgBlock(String codeOrMessage) {
    final upper = codeOrMessage.toUpperCase();
    return upper.contains('BACKGROUND') ||
        upper.contains('NOT_RESUMED') ||
        upper.contains('FOREGROUND_SERVICE_START_NOT_ALLOWED');
  }

  @visibleForTesting
  static const int debugMaxCmdSamples = _maxCmdSamples;
  @visibleForTesting
  static const double debugSpeechRmsThreshold = _speechRmsThreshold;
  @visibleForTesting
  static const int debugEndpointMinSpeechMs = _endpointMinSpeechMs;
  @visibleForTesting
  static const int debugEndpointSilenceMs = _endpointSilenceMs;
  @visibleForTesting
  static const int debugCallConfirmSilenceMs = _callConfirmSilenceMs;
  @visibleForTesting
  static const int debugPostTtsSuppressMs = _postTtsSuppressMs;
  @visibleForTesting
  static const int debugQuietTurnCooldownMs = _quietTurnCooldownMs;
  @visibleForTesting
  static bool shouldSpeakOwnerFailure({
    required bool speakReply,
    required bool isExplicitPtt,
    required double score,
  }) =>
      speakReply && (isExplicitPtt || score > 0);
  @visibleForTesting
  static Float32List trimCommandAudioForTest(Float32List audio) => _trimCommandAudio(audio);

  /// Arms continuous user-visible foreground listening for "Hey Jarvis" / "Jarvis".
  /// Transitions `arming -> live` ONLY after receiving `status == 'capturing'`
  /// and at least 1 audio frame within 5 s, with a single clean retry.
  Future<void> armWakeAssistant() async {
    if (armState.value == VoiceArmState.live ||
        armState.value == VoiceArmState.arming) {
      return;
    }
    if (armState.value == VoiceArmState.stopping) {
      final activeStop = _activeStopFuture;
      if (activeStop != null) {
        try {
          await activeStop.timeout(const Duration(seconds: 3));
        } catch (_) {
          return;
        }
      }
      if (armState.value == VoiceArmState.stopping) return;
    }

    ensureWakeEventListener();
    await loadKwsSensitivity();
    final preset = kwsSensitivity.value;
    Object? lastError;

    for (var attempt = 1; attempt <= 2; attempt++) {
      try {
        await _armWakeAttempt(preset: preset, attempt: attempt);
        return;
      } catch (e) {
        lastError = e;
        unawaited(_bridge.logVoiceDiag(
          'arm attempt=$attempt failed type=${e.runtimeType}',
        ));
        await _stopInternal(
          userInitiated: false,
          clearArmedPref: false,
          leaveStateDisarmed: attempt == 1,
        );
        if (attempt == 1) {
          final ack = _stopAckCompleter;
          if (ack != null && !ack.isCompleted) {
            try {
              await ack.future.timeout(const Duration(seconds: 3));
            } catch (_) {}
          } else {
            await Future<void>.delayed(const Duration(milliseconds: 500));
          }
        }
      }
    }

    final rawErr = '$lastError';
    final code = rawErr.contains('TimeoutException') ? 'ARM_TIMEOUT' : 'ARM_FAILED';
    final message = rawErr.contains('TimeoutException')
        ? 'Microphone did not deliver audio within ${_armConfirmTimeoutSeconds}s. Tap Re-arm.'
        : 'Could not start microphone ($rawErr).';
    armState.value = VoiceArmState.error;
    armErrorCode.value = code;
    armErrorMessage.value = message;
    isArmed.value = false;
    holoState.value = AssistantHoloState.error;
    statusText.value = message;
    if (!_isTransientBgBlock(rawErr)) {
      unawaited(_bridge.setArmedPref(false));
    }
    diagSnapshot.value = _buildDiagSnapshot();
    throw StateError(message);
  }

  Future<void> _armWakeAttempt({
    required KwsSensitivity preset,
    required int attempt,
  }) async {
    armState.value = VoiceArmState.arming;
    armErrorCode.value = '';
    armErrorMessage.value = '';
    holoState.value = AssistantHoloState.listening;
    statusText.value = attempt == 1
        ? 'Arming microphone…'
        : 'Retrying microphone arm…';
    diagSnapshot.value = _buildDiagSnapshot();

    final lease = await ModelStore().acquireKwsPackLease();
    final pack = lease?.pack;
    if (pack == null || lease == null) {
      await lease?.close();
      throw StateError(
        'Bundled wake-word pack is still installing. Open Model Manager to verify offline models.',
      );
    }

    _kwsLease = lease;
    final worker = SherpaKwsWorker(maxOutstandingFrames: 12, stopOnWake: false);
    _kwsWorker = worker;
    try {
      await worker.start(
        pack,
        keywordsScore: preset.keywordsScore,
        keywordsThreshold: preset.keywordsThreshold,
        maxActivePaths: preset.maxActivePaths,
      );
    } catch (_) {
      _kwsWorker = null;
      _kwsLease = null;
      await worker.dispose();
      await lease.close();
      rethrow;
    }

    _armedFrameCount = 0;
    _framesReceived = 0;
    _framesFedToKws = 0;
    _framesDroppedBusy = 0;
    _lastProcessedByKws = 0;
    _lastWakeHits = 0;
    _quietFramesCount = 0;
    _kwsGatePaused = false;
    _wakeSegActive = false;
    _wakeSegVoicedStreak = 0;
    _wakeSegBuffer.clear();
    _lastRms = 0.0;
    _ambientRmsEma = 0.0;
    _overflowTimestamps.clear();
    final captureId = 'wake_${DateTime.now().microsecondsSinceEpoch}';
    _activeCaptureId = captureId;
    final capCompleter = Completer<void>();
    final frameCompleter = Completer<void>();
    _armCapturingCompleter = capCompleter;
    _armFirstFrameCompleter = frameCompleter;

    unawaited(_bridge.logVoiceDiag(
      'arm start mode=jarvis_kws attempt=$attempt captureId=$captureId preset=${preset.name} lifecycle=${_readLifecycleState()}',
    ));

    _kwsSub = worker.detections.listen(
      (kw) => unawaited(_onWakeDetected(kw)),
      onError: (Object err) {
        unawaited(_bridge.logVoiceDiag('kws error type=${err.runtimeType}'));
        if (!capCompleter.isCompleted) capCompleter.completeError(err);
        if (!frameCompleter.isCompleted) frameCompleter.completeError(err);
        statusText.value = 'Wake engine error: $err';
        if (armState.value == VoiceArmState.live) {
          unawaited(stop(
            userInitiated: false,
            errorCode: 'KWS_ERROR',
            errorMessage: 'Wake engine stopped unexpectedly. Tap Re-arm.',
          ));
        }
      },
    );

    _audioSub = _bridge.voiceCaptureEvents.listen(
      (event) => _onAudioEvent(event, worker, captureId),
      onError: (Object err) {
        unawaited(_bridge.logVoiceDiag('mic stream error type=${err.runtimeType}'));
        if (!capCompleter.isCompleted) capCompleter.completeError(err);
        if (!frameCompleter.isCompleted) frameCompleter.completeError(err);
        statusText.value = 'Microphone stream error: $err';
        if (armState.value == VoiceArmState.live) {
          unawaited(stop(
            userInitiated: false,
            errorCode: 'STREAM_ERROR',
            errorMessage: 'Microphone stream stopped unexpectedly. Tap Re-arm.',
          ));
        }
      },
    );

    try {
      await _bridge.startVoiceCapture(captureId: captureId);
      await Future.wait([
        capCompleter.future,
        frameCompleter.future,
      ]).timeout(const Duration(seconds: _armConfirmTimeoutSeconds));
    } finally {
      if (identical(_armCapturingCompleter, capCompleter)) {
        _armCapturingCompleter = null;
      }
      if (identical(_armFirstFrameCompleter, frameCompleter)) {
        _armFirstFrameCompleter = null;
      }
    }

    isArmed.value = true;
    armState.value = VoiceArmState.live;
    holoState.value = AssistantHoloState.listening;
    statusText.value = 'Armed · say "Hey Jarvis"';
    unawaited(_bridge.setArmedPref(true));
    unawaited(_updateBgNotification('NORYX is armed', 'Say "Hey Jarvis" — works offline'));
    _diagTimer?.cancel();
    _diagTimer = Timer.periodic(const Duration(seconds: 2), (_) => _emitDiagSummary());
    diagSnapshot.value = _buildDiagSnapshot();
  }

  String _readLifecycleState() {
    try {
      return WidgetsBinding.instance.lifecycleState?.name ?? 'null';
    } catch (_) {
      return 'unbound';
    }
  }

  VoiceDiagSnapshot _buildDiagSnapshot() {
    final worker = _kwsWorker;
    if (worker != null) {
      _lastProcessedByKws = worker.framesProcessedByKws;
      _lastWakeHits = worker.wakeHits;
    }
    return VoiceDiagSnapshot(
      framesReceived: _framesReceived,
      framesFedToKws: _framesFedToKws,
      framesDroppedBusy: _framesDroppedBusy,
      framesProcessedByKws: _lastProcessedByKws,
      wakeHits: _lastWakeHits,
      pendingFrames: worker?.pendingFrames ?? 0,
      lifecycleState: _readLifecycleState(),
      armed: isArmed.value,
      capturingCmd: _capturingCommand,
      processingTurn: _processingTurn,
      lastRms: _lastRms,
    );
  }

  void _emitDiagSummary() {
    final s = _buildDiagSnapshot();
    diagSnapshot.value = s;
    unawaited(_bridge.logVoiceDiag(
      'framesReceived=${s.framesReceived} '
      'framesFedToKws=${s.framesFedToKws} '
      'framesDroppedBusy=${s.framesDroppedBusy} '
      'framesProcessedByKws=${s.framesProcessedByKws} '
      'wakeHits=${s.wakeHits} '
      'pending=${s.pendingFrames} '
      'lifecycle=${s.lifecycleState} '
      'armed=${s.armed} '
      'capturingCmd=${s.capturingCmd} '
      'processingTurn=${s.processingTurn} '
      'lastRms=${s.lastRms.toStringAsFixed(4)}',
    ));
  }

  /// Records a single voice sample in-memory (works both when armed AND when
  /// KWS is NOT downloaded!). Properly surfaces native errors and retries
  /// cleanly if a prior AudioRecord reader thread is still exiting.
  Future<Float32List> captureSingleUtterance({
    Duration duration = const Duration(seconds: 4),
    bool stopOnSilence = false,
  }) async {
    final alreadyArmed = isArmed.value;
    StreamSubscription<Object?>? tempSub;
    String? tempCaptureId;
    final completer = Completer<Float32List>();
    _cmdBuffer.clear();
    _capturingEnrollmentSample = true;
    final startedAt = DateTime.now();
    var heardSpeech = false;
    var lastSpeech = startedAt;
    var sawCaptureActive = alreadyArmed;

    void finish([Float32List? override]) {
      if (!completer.isCompleted) {
        _capturingEnrollmentSample = false;
        _activeSampleCallback = null;
        final result = override ?? Float32List.fromList(_cmdBuffer);
        _cmdBuffer.clear();
        completer.complete(result);
      }
    }

    void fail(Object error) {
      if (!completer.isCompleted) {
        _capturingEnrollmentSample = false;
        _activeSampleCallback = null;
        _cmdBuffer.clear();
        completer.completeError(error);
      }
    }

    final timer = Timer(duration, finish);

    void consumeSamples(Float32List samples) {
      final rms = _updateAudioEnergy(samples);
      if (!_capturingEnrollmentSample) return;
      _cmdBuffer.addAll(samples);
      if (stopOnSilence) {
        final now = DateTime.now();
        if (rms >= _speechRmsThreshold) {
          heardSpeech = true;
          lastSpeech = now;
        }
        if (heardSpeech &&
            now.difference(startedAt).inMilliseconds >= _endpointMinSpeechMs &&
            now.difference(lastSpeech).inMilliseconds >= _endpointSilenceMs) {
          finish();
        }
      }
    }

    _activeSampleCallback = consumeSamples;

    try {
      if (!alreadyArmed) {
        // Give a just-finished AudioRecord thread a brief head start to exit
        // before requesting a new session so rapid mic taps don't bounce off
        // CAPTURE_STOP_IN_PROGRESS.
        final lastStop = _lastTempCaptureStoppedAt;
        if (lastStop != null) {
          final gapMs = DateTime.now().difference(lastStop).inMilliseconds;
          if (gapMs < 250) {
            await Future<void>.delayed(Duration(milliseconds: 250 - gapMs));
          }
        }

        var retryStopped = Completer<void>();
        var currentId = 'ptt_${DateTime.now().microsecondsSinceEpoch}';
        tempCaptureId = currentId;

        tempSub = _bridge.voiceCaptureEvents.listen(
          (event) {
            if (event is! Map) return;
            final evId = event['captureId'];
            final type = event['type'];
            if (type == 'status') {
              final st = event['status'];
              if (st == 'capturing' && (evId == null || evId == currentId)) {
                sawCaptureActive = true;
                unawaited(_bridge.logVoiceDiag('status=capturing captureId=$currentId ptt=true'));
                if (stopOnSilence) {
                  statusText.value = 'Listening… speak your command';
                }
              } else if (st == 'stopped' && !sawCaptureActive && !retryStopped.isCompleted) {
                unawaited(_bridge.logVoiceDiag('status=stopped captureId=$currentId ptt=true preCapture=true'));
                retryStopped.complete();
              }
              return;
            }
            if (type == 'error') {
              final code = '${event['code'] ?? 'AUDIO_ERROR'}';
              final msg = '${event['message'] ?? code}';
              unawaited(_bridge.logVoiceDiag('error code=$code captureId=$currentId ptt=true'));
              if ((code == 'CAPTURE_STOP_IN_PROGRESS' ||
                      code == 'PREVIOUS_CAPTURE_STOP_UNCONFIRMED') &&
                  !sawCaptureActive &&
                  !retryStopped.isCompleted) {
                retryStopped.complete();
                return;
              }
              fail(StateError('$msg ($code)'));
              return;
            }
            if (type != 'audio') return;
            if (evId != null && evId != currentId) return;
            sawCaptureActive = true;
            final frame = VoiceAudioFrame.fromEvent(event);
            consumeSamples(decodePcm16Le(frame.pcm16));
          },
          onError: (Object err) => fail(StateError('Microphone stream error: $err')),
        );

        await _bridge.startVoiceCapture(captureId: currentId);

        // If the previous reader was still releasing when we tapped mic,
        // wait briefly and retry start with a fresh captureId.
        var retries = 0;
        while (!sawCaptureActive && !completer.isCompleted && retries < 2) {
          await Future.any([
            retryStopped.future,
            Future<void>.delayed(const Duration(milliseconds: 500)),
          ]);
          if (sawCaptureActive || completer.isCompleted || !retryStopped.isCompleted) {
            break;
          }
          retries++;
          retryStopped = Completer<void>();
          currentId = 'ptt_${DateTime.now().microsecondsSinceEpoch}_$retries';
          tempCaptureId = currentId;
          await Future<void>.delayed(const Duration(milliseconds: 220));
          await _bridge.startVoiceCapture(captureId: currentId);
        }
      }
      return await completer.future;
    } finally {
      timer.cancel();
      _capturingEnrollmentSample = false;
      _activeSampleCallback = null;
      audioEnergy.value = 0.0;
      if (tempCaptureId != null) {
        try { await _bridge.stopVoiceCapture(captureId: tempCaptureId); } catch (_) {}
        _lastTempCaptureStoppedAt = DateTime.now();
      }
      await tempSub?.cancel();
    }
  }

  /// Releases warm Whisper, TTS, and Speaker isolates immediately.
  Future<void> releaseIdleModels() async {
    await _whisper.unload();
    await _tts.releaseIdleModels();
    await _ownerVoice.releaseIdleModels();
  }

  Future<bool> _ensureMicAndNotificationPermissions() async {
    var mic = await Permission.microphone.status;
    if (!mic.isGranted) mic = await Permission.microphone.request();
    var notif = await Permission.notification.status;
    if (!notif.isGranted) notif = await Permission.notification.request();
    if (!mic.isGranted || !notif.isGranted) {
      const msg = 'Grant Microphone and Notifications first in Permissions.';
      holoState.value = AssistantHoloState.error;
      statusText.value = msg;
      lastReply.value = msg;
      return false;
    }
    return true;
  }

  /// Manually opens the golden particle entity & runs ONE voice turn
  /// (works both when armed AND without requiring the KWS model pack!).
  Future<void> triggerManualWakeTurn({bool fromAssistant = false}) async {
    if (_processingTurn || _capturingCommand) return;
    final permitted = await _ensureMicAndNotificationPermissions();
    if (!permitted) return;
    if (isArmed.value) {
      await _onWakeDetected(fromAssistant ? 'ASSISTANT_TRIGGER' : 'PUSH_TO_TALK');
      return;
    }
    _wakeSegActive = false;
    _wakeSegVoicedStreak = 0;
    _wakeSegBuffer.clear();
    _processingTurn = true;
    _turnStartedInBg = appInBackground;
    final gen = ++_turnGeneration;
    lastTranscript.value = '';
    lastReply.value = '';
    lastPerfSummary.value = '';
    holoState.value = AssistantHoloState.capturingCommand;
    statusText.value = 'Listening… speak your command';
    if (appInBackground) {
      final locked = await _bridge.isDeviceLocked();
      if (locked) {
        unawaited(_bridge.triggerWakeOverlay(label: 'Listening… say your command').catchError((_) {}));
      } else {
        unawaited(_bridge.updateOverlayState(state: 'listening', text: 'Listening…'));
      }
    } else {
      overlayOpen.value = true;
    }
    try {
      final audio = await captureSingleUtterance(
        duration: const Duration(seconds: 8),
        stopOnSilence: true,
      );
      if (gen != _turnGeneration) return;
      await _processCommandAudio(audio, isExplicitPtt: true, turnGen: gen);
    } catch (e) {
      holoState.value = AssistantHoloState.error;
      statusText.value = 'Microphone error: $e';
      lastReply.value = '$e';
      if (_turnStartedInBg) {
        unawaited(_bridge.updateOverlayState(state: 'error', text: 'Mic error', autoHideMs: 2500));
      }
      _processingTurn = false;
      _turnStartedInBg = false;
    }
  }

  /// Captures one spoken command directly from the Assistant/Home tab and returns
  /// the transcript + reply so the screen can render it inline and speak it.
  Future<void> _updateBgNotification(String title, String text) async {
    if (!isArmed.value) return;
    try {
      await _bridge.updateVoiceNotification(title: title, text: text);
    } catch (_) {}
  }

  Future<({String transcript, String reply, PendingVoiceCall? callPrompt})>
      captureAndRunChatVoiceTurn() async {
    if (_processingTurn || _capturingCommand) {
      return (transcript: '', reply: 'Already processing a voice turn.', callPrompt: null);
    }
    final permitted = await _ensureMicAndNotificationPermissions();
    if (!permitted) {
      return (transcript: '', reply: lastReply.value, callPrompt: null);
    }
    _wakeSegActive = false;
    _wakeSegVoicedStreak = 0;
    _wakeSegBuffer.clear();
    _processingTurn = true;
    isCapturingPtt.value = true;
    lastTranscript.value = '';
    lastReply.value = '';
    lastPerfSummary.value = '';
    holoState.value = AssistantHoloState.capturingCommand;
    statusText.value = 'Listening… speak now';
    try {
      final audio = await captureSingleUtterance(
        duration: const Duration(seconds: 8),
        stopOnSilence: true,
      );
      final outcome = await _evaluateCommandAudio(
        audio,
        speakReply: true,
        isExplicitPtt: true,
      );
      return outcome;
    } finally {
      isCapturingPtt.value = false;
      _processingTurn = false;
      audioEnergy.value = 0.0;
      if (isArmed.value) {
        holoState.value = AssistantHoloState.listening;
        statusText.value = 'Armed · say "Hey Jarvis"';
      } else {
        holoState.value = AssistantHoloState.idle;
        statusText.value = 'Stopped · microphone off';
      }
    }
  }

  /// Confirms or cancels a pending voice call from either tap UI or verbal "yes"/"no".
  Future<String> resolvePendingCall({required bool confirmed}) async {
    final pending = pendingCall.value;
    pendingCall.value = null;
    _awaitingCallReply = false;
    if (pending == null) return 'No pending call.';
    try {
      final res = await _router.confirmCall(
        request: pending.request,
        selected: pending.selected,
        principal: ActionPrincipal.interactiveUi,
        userConfirmed: confirmed,
        preferDirectCall: pending.directCallEligible,
      );
      lastReply.value = res.message;
      statusText.value = res.message;
      holoState.value = confirmed ? AssistantHoloState.speaking : AssistantHoloState.idle;
      await _speakGuarded(res.message);
      return res.message;
    } catch (e) {
      final msg = 'Call failed: $e';
      lastReply.value = msg;
      statusText.value = msg;
      await _speakGuarded(msg);
      return msg;
    }
  }

  void _onAudioEvent(Object? event, SherpaKwsWorker worker, String captureId) {
    if (event is! Map) return;
    if (event['captureId'] != null && event['captureId'] != captureId) return;
    final type = event['type'];
    if (type == 'status') {
      final st = event['status'];
      if (st == 'capturing') {
        unawaited(_bridge.logVoiceDiag('status=capturing captureId=$captureId armed=${isArmed.value} state=${armState.value.name}'));
        if (!(_armCapturingCompleter?.isCompleted ?? true)) {
          _armCapturingCompleter!.complete();
        }
        if (isArmed.value && !_processingTurn && !_capturingCommand) {
          statusText.value = 'Armed · say "Hey Jarvis"';
        }
      } else if (st == 'stopped') {
        if (_stopAckCaptureId == captureId &&
            !(_stopAckCompleter?.isCompleted ?? true)) {
          _stopAckCompleter!.complete();
        }
        if (!(_armCapturingCompleter?.isCompleted ?? true)) {
          _armCapturingCompleter!.completeError(StateError('CAPTURE_STOPPED_EARLY'));
        }
        if (!(_armFirstFrameCompleter?.isCompleted ?? true)) {
          _armFirstFrameCompleter!.completeError(StateError('CAPTURE_STOPPED_EARLY'));
        }
        if (armState.value == VoiceArmState.live) {
          unawaited(_bridge.logVoiceDiag('status=stopped unexpected=true captureId=$captureId'));
          unawaited(stop(
            userInitiated: false,
            errorCode: 'UNEXPECTED_STOP',
            errorMessage: 'Microphone stopped unexpectedly. Tap Re-arm.',
          ));
        }
      }
      return;
    }
    if (type == 'error') {
      final code = '${event['code'] ?? 'AUDIO_ERROR'}';
      final msg = '${event['message'] ?? code}';
      unawaited(_bridge.logVoiceDiag('error code=$code captureId=$captureId state=${armState.value.name}'));
      if (code == 'AUDIO_EVENT_QUEUE_OVERFLOW') {
        final now = DateTime.now();
        _overflowTimestamps.removeWhere((t) => now.difference(t) > _overflowWindow);
        _overflowTimestamps.add(now);
        unawaited(_bridge.logVoiceDiag('overflow transient count=${_overflowTimestamps.length}/$_overflowLimitInWindow'));
        if (_overflowTimestamps.length < _overflowLimitInWindow) {
          return;
        }
      }
      if (!(_armCapturingCompleter?.isCompleted ?? true)) {
        _armCapturingCompleter!.completeError(StateError('$msg ($code)'));
      }
      if (!(_armFirstFrameCompleter?.isCompleted ?? true)) {
        _armFirstFrameCompleter!.completeError(StateError('$msg ($code)'));
      }
      statusText.value = 'Microphone error: $msg ($code)';
      holoState.value = AssistantHoloState.error;
      if (armState.value == VoiceArmState.live) {
        unawaited(stop(
          userInitiated: false,
          errorCode: code,
          errorMessage: code == 'AUDIO_EVENT_QUEUE_OVERFLOW'
              ? 'Audio queue overflowed repeatedly. Tap Re-arm.'
              : 'Microphone error ($code). Tap Re-arm.',
        ));
      }
      return;
    }
    if (type != 'audio') return;
    final frame = VoiceAudioFrame.fromEvent(event);
    final samples = decodePcm16Le(frame.pcm16);
    _armedFrameCount++;
    _framesReceived++;
    if (!(_armFirstFrameCompleter?.isCompleted ?? true)) {
      _armFirstFrameCompleter!.complete();
    }

    if (_capturingEnrollmentSample) {
      final cb = _activeSampleCallback;
      if (cb != null) {
        cb(samples);
      } else {
        _updateAudioEnergy(samples);
        _cmdBuffer.addAll(samples);
      }
      return;
    }

    final rms = _updateAudioEnergy(samples);

    if (_tts.isSpeaking.value) {
      // Echo suppression: never feed our own TTS voice into KWS or command buffer.
      _preRollBuffer.clear();
      return;
    }

    if (_capturingCommand) {
      _cmdBuffer.addAll(samples);
      final now = DateTime.now();
      final adaptiveThreshold =
          math.max(_speechRmsThreshold, _ambientRmsEma * 2.2).clamp(_speechRmsThreshold, 0.065);
      if (rms >= adaptiveThreshold) {
        _heardSpeechInCmd = true;
        _lastSpeechAt = now;
      }
      final elapsed = _cmdStartedAt == null ? Duration.zero : now.difference(_cmdStartedAt!);
      final silenceFor = _lastSpeechAt == null ? Duration.zero : now.difference(_lastSpeechAt!);
      final maxMs = _awaitingCallReply ? 4500 : 8000;
      final silenceLimitMs = _awaitingCallReply ? _callConfirmSilenceMs : _endpointSilenceMs;
      if (_cmdBuffer.length >= _maxCmdSamples ||
          elapsed.inMilliseconds >= maxMs ||
          (_heardSpeechInCmd &&
              elapsed.inMilliseconds >= _endpointMinSpeechMs &&
              silenceFor.inMilliseconds >= silenceLimitMs)) {
        _capturingCommand = false;
        final audio = Float32List.fromList(_cmdBuffer);
        _cmdBuffer.clear();
        if (_awaitingCallReply) {
          unawaited(_processCallConfirmationAudio(audio));
        } else {
          unawaited(_processCommandAudio(audio));
        }
      }
      return;
    }

    // Track rolling ambient noise floor while idle armed so noisy rooms
    // (fans, TV, YouTube) don't lock command capture for the full 8 seconds.
    if (rms > 0 && rms < 0.08) {
      _ambientRmsEma = _ambientRmsEma == 0.0
          ? rms
          : (_ambientRmsEma * 0.92 + rms * 0.08);
    }

    final suppress = _suppressKwsUntil;
    if (suppress != null && DateTime.now().isBefore(suppress)) return;

    // Keep a ~300 ms pre-roll ring buffer so fast "Hey Jarvis, open WhatsApp"
    // utterances capture seamlessly in one breath with zero waiting.
    _preRollBuffer.addAll(samples);
    if (_preRollBuffer.length > _preRollMaxSamples) {
      _preRollBuffer.removeRange(0, _preRollBuffer.length - _preRollMaxSamples);
    }

    // Low-battery silence gate: skip neural KWS inference after 800 ms of near-silence
    // while keeping the 300 ms pre-roll ring warm so no opening syllable is missed.
    if (rms < _kwsSilenceGateRms) {
      _quietFramesCount++;
      if (_quietFramesCount >= _kwsSilenceFramesBeforePause) {
        _kwsGatePaused = true;
        _framesDroppedBusy++;
        return;
      }
    } else {
      final wasPaused = _kwsGatePaused;
      _quietFramesCount = 0;
      _kwsGatePaused = false;
      if (wasPaused &&
          _preRollBuffer.isNotEmpty &&
          !_processingTurn &&
          worker.isRunning &&
          worker.pendingFrames < 9) {
        try {
          worker.addPcm(Float32List.fromList(_preRollBuffer));
          _framesFedToKws++;
        } catch (_) {}
      }
    }

    if (!_processingTurn && worker.isRunning && worker.pendingFrames < 10) {
      try {
        worker.addPcm(samples);
        _framesFedToKws++;
      } catch (e) {
        _framesDroppedBusy++;
        statusText.value = 'Wake engine backpressure: $e';
      }
    } else {
      _framesDroppedBusy++;
    }

    // Stage 2 (reliable real-mic backup): capture voiced segments using the
    // real measured noise floor (RMX3853 fan floor ~0.022-0.026, speech ~0.09+)
    // and verify "Hey Jarvis" via Whisper Distil-Small EN.
    if (!_processingTurn && !_capturingCommand) {
      final now = DateTime.now();
      final wakeSegTh = math.max(0.045, _ambientRmsEma * 2.5).clamp(0.045, 0.11);
      if (!_wakeSegActive) {
        if (rms >= wakeSegTh) {
          _wakeSegVoicedStreak++;
          if (_wakeSegVoicedStreak >= 2) {
            _wakeSegActive = true;
            _wakeSegVoicedStreak = 0;
            _wakeSegBuffer
              ..clear()
              ..addAll(_preRollBuffer)
              ..addAll(samples);
            _wakeSegStartedAt = now;
            _wakeSegLastSpeechAt = now;
          }
        } else {
          _wakeSegVoicedStreak = 0;
        }
      } else {
        _wakeSegBuffer.addAll(samples);
        if (rms >= wakeSegTh * 0.7) {
          _wakeSegLastSpeechAt = now;
        }
        final segElapsed = _wakeSegStartedAt == null
            ? 0
            : now.difference(_wakeSegStartedAt!).inMilliseconds;
        final segSilence = _wakeSegLastSpeechAt == null
            ? 0
            : now.difference(_wakeSegLastSpeechAt!).inMilliseconds;
        if (_wakeSegBuffer.length >= _wakeSegMaxSamples ||
            segElapsed >= _wakeSegMaxMs ||
            segSilence >= _wakeSegSilenceMs) {
          _wakeSegActive = false;
          _wakeSegVoicedStreak = 0;
          final segSamples = _wakeSegBuffer.length >= _wakeSegMinSamples
              ? Float32List.fromList(_wakeSegBuffer)
              : null;
          _wakeSegBuffer.clear();
          if (segSamples != null) {
            unawaited(_verifyWakeSegmentWithWhisper(segSamples));
          }
        }
      }
    }
    if (_armedFrameCount == 1 && isArmed.value && !_processingTurn) {
      statusText.value = 'Armed · say "Hey Jarvis"';
    }
  }

  double _updateAudioEnergy(Float32List samples) {
    if (samples.isEmpty) return 0;
    var sumSq = 0.0;
    for (var i = 0; i < samples.length; i++) {
      sumSq += samples[i] * samples[i];
    }
    final rms = math.sqrt(sumSq / samples.length);
    _lastRms = rms;
    audioEnergy.value = (rms * 8.0).clamp(0.0, 1.0);
    return rms;
  }

  Future<void> _onWakeDetected(String keyword) async {
    final safeKw = keyword.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');
    if (_processingTurn || _capturingCommand || _tts.isSpeaking.value) {
      unawaited(_bridge.logVoiceDiag(
        'wake ignored kw=$safeKw processing=$_processingTurn capturing=$_capturingCommand speaking=${_tts.isSpeaking.value}',
      ));
      return;
    }
    _wakeSegActive = false;
    _wakeSegVoicedStreak = 0;
    _wakeSegBuffer.clear();
    _processingTurn = true;
    final inBg = appInBackground;
    final isHomeInline = isHomeInlineActive;
    _turnStartedInBg = inBg;
    final gen = ++_turnGeneration;
    unawaited(_bridge.logVoiceDiag(
      'wake hit kw=$safeKw lifecycle=${_readLifecycleState()} inline=$isHomeInline bg=$inBg homeTab=$homeTabSelected',
    ));
    lastTranscript.value = '';
    lastReply.value = '';
    lastPerfSummary.value = '';
    pendingCall.value = null;
    _awaitingCallReply = false;
    holoState.value = AssistantHoloState.wakeDetected;
    statusText.value = 'Listening… say your command';

    // Start buffering command audio IMMEDIATELY (with pre-roll) before any
    // async overlay IPC or model load so zero opening words are ever lost.
    _cmdBuffer
      ..clear()
      ..addAll(_preRollBuffer);
    _preRollBuffer.clear();
    _heardSpeechInCmd = false;
    _cmdStartedAt = DateTime.now();
    _lastSpeechAt = DateTime.now();
    _capturingCommand = true;
    holoState.value = AssistantHoloState.capturingCommand;
    diagSnapshot.value = _buildDiagSnapshot();

    if (_tts.chimeOnlyReplies.value) {
      unawaited(_tts.playChime(NoryxChimeKind.wake));
    }

    // Never push WakeOverlayScreen or launch MainActivity when unlocked in background.
    unawaited(_presentWakeUi(
      inBg: inBg,
      isHomeInline: isHomeInline,
      turnGen: gen,
    ));
  }

  Future<void> _presentWakeUi({
    required bool inBg,
    required bool isHomeInline,
    required int turnGen,
  }) async {
    if (inBg) {
      final locked = await _bridge.isDeviceLocked();
      if (turnGen != _turnGeneration) return;
      if (locked) {
        unawaited(_bridge.logVoiceDiag('triggerWakeOverlay call locked=true bg=true'));
        unawaited(_bridge.triggerWakeOverlay(label: 'Listening… say your command').catchError((_) {}));
      } else {
        unawaited(_bridge.logVoiceDiag('overlay pill listening bg=true locked=false'));
        unawaited(_bridge.updateOverlayState(state: 'listening', text: 'Listening…'));
      }
      return;
    }
    if (!isHomeInline) {
      unawaited(_bridge.logVoiceDiag('triggerWakeOverlay call bg=false homeTab=$homeTabSelected'));
      unawaited(_bridge.triggerWakeOverlay(label: 'Listening… say your command').catchError((_) {}));
    } else {
      unawaited(_bridge.logVoiceDiag('triggerWakeOverlay skipped inline=true'));
    }
  }

  Future<void> _speakGuarded(
    String text, {
    NoryxChimeKind chime = NoryxChimeKind.done,
  }) async {
    if (!_tts.voiceRepliesEnabled.value) return;
    await _tts.loadVoicePreferences();
    if (_tts.chimeOnlyReplies.value) {
      await _tts.playChime(chime);
      _suppressKwsUntil = DateTime.now().add(const Duration(milliseconds: _postChimeSuppressMs));
      return;
    }
    final res = await _tts.speak(text);
    _suppressKwsUntil = DateTime.now().add(const Duration(milliseconds: _postTtsSuppressMs));
    if (!res.spoken && res.error != null) {
      statusText.value = '${statusText.value}\n(${res.error})';
    }
  }

  void _applyQuietWakeCooldown() {
    _preRollBuffer.clear();
    final until = DateTime.now().add(const Duration(milliseconds: _quietTurnCooldownMs));
    final current = _suppressKwsUntil;
    if (current == null || until.isAfter(current)) {
      _suppressKwsUntil = until;
    }
  }

  Future<void> _verifyWakeSegmentWithWhisper(Float32List audio16k) async {
    if (_processingTurn || _capturingCommand || !isArmed.value) {
      audio16k.fillRange(0, audio16k.length, 0);
      return;
    }
    _processingTurn = true;
    final inBg = appInBackground;
    final gen = ++_turnGeneration;
    final sw = Stopwatch()..start();
    try {
      final asrFiles = await _findAsrModel();
      if (asrFiles == null || gen != _turnGeneration || !isArmed.value) return;
      final vadPath = await _findVadModelPath();
      final trimmed = _trimCommandAudio(audio16k);
      if (trimmed.length < _sampleRate ~/ 4) return;
      final raw = await _whisper.transcribe(
        descriptor: asrFiles,
        languageHint: asrLanguageHint.value,
        vadPath: vadPath,
        samples: trimmed,
      );
      sw.stop();
      if (gen != _turnGeneration || !isArmed.value) return;
      final matched = hasJarvisWakePhrase(raw);
      unawaited(_bridge.logVoiceDiag('wake_check matched=$matched chars=${raw.trim().length} ms=${sw.elapsedMilliseconds} bg=$inBg'));
      if (!matched) {
        _suppressKwsUntil = DateTime.now().add(const Duration(milliseconds: 1200));
        if (inBg) {
          await _whisper.unload();
        }
        return;
      }
      _lastWakeHits++;
      final cmdPart = stripWakePrefixForCommand(raw);
      if (cmdPart.isEmpty) {
        if (inBg) {
          await _whisper.unload();
        }
        _processingTurn = false;
        await _onWakeDetected('WHISPER_JARVIS');
        return;
      }
      // One-breath "Hey Jarvis, open WhatsApp": execute immediately!
      _turnStartedInBg = inBg;
      await _presentWakeUi(
        inBg: inBg,
        isHomeInline: isHomeInlineActive,
        turnGen: gen,
      );
      await _processCommandAudio(
        audio16k,
        isExplicitPtt: false,
        turnGen: gen,
        precomputedTranscript: cmdPart,
      );
      return;
    } catch (e) {
      unawaited(_bridge.logVoiceDiag('wake_check err=${e.runtimeType}'));
      if (inBg) {
        try { await _whisper.unload(); } catch (_) {}
      }
    } finally {
      if (gen == _turnGeneration && !_capturingCommand && !_awaitingCallReply) {
        _turnStartedInBg = false;
        _processingTurn = false;
        if (isArmed.value) {
          holoState.value = AssistantHoloState.listening;
          statusText.value = 'Armed · say "Hey Jarvis"';
        }
      }
      audio16k.fillRange(0, audio16k.length, 0);
    }
  }

  Future<void> _processCommandAudio(
    Float32List audio16k, {
    bool isExplicitPtt = false,
    int? turnGen,
    String? precomputedTranscript,
  }) async {
    final gen = turnGen ?? _turnGeneration;
    final inBg = _turnStartedInBg || appInBackground;
    var cancelledSilently = false;
    try {
      final outcome = await _evaluateCommandAudio(
        audio16k,
        speakReply: true,
        isExplicitPtt: isExplicitPtt,
        turnGen: gen,
        precomputedTranscript: precomputedTranscript,
      );
      if (gen != _turnGeneration) return;
      cancelledSilently = outcome.transcript.isEmpty && outcome.reply.isEmpty;
      if (outcome.callPrompt != null && isArmed.value) {
        _awaitingCallReply = true;
        _cmdBuffer.clear();
        _heardSpeechInCmd = false;
        _cmdStartedAt = DateTime.now();
        _lastSpeechAt = DateTime.now();
        _capturingCommand = true;
        holoState.value = AssistantHoloState.capturingCommand;
        final callPromptText = 'Say "Yes" to call ${outcome.callPrompt!.selected.name}, or "No" to cancel.';
        statusText.value = callPromptText;
        if (inBg) {
          unawaited(_bridge.updateOverlayState(state: 'listening', text: 'Confirm call: Yes / No'));
        }
        return;
      }
      if (cancelledSilently || (outcome.transcript.isEmpty && !isExplicitPtt)) {
        _applyQuietWakeCooldown();
        await dismissOverlay();
      } else if (!isExplicitPtt && outcome.transcript.isNotEmpty) {
        if (inBg) {
          unawaited(_updateBgNotification(
            'NORYX: ${outcome.transcript}',
            outcome.reply.isNotEmpty ? outcome.reply : 'Done',
          ));
          unawaited(_bridge.updateOverlayState(
            state: 'speaking',
            text: outcome.reply.isNotEmpty ? outcome.reply : 'Done',
            autoHideMs: 2500,
          ));
          // Clear ONLY the stale wake notification (6401); do NOT call
          // dismissWakeOverlay() or it immediately destroys the speaking pill!
          unawaited(_bridge.cancelWakeNotification());
        } else {
          // Clear stale wake banner/state in foreground.
          try { await _bridge.dismissWakeOverlay(); } catch (_) {}
        }
      } else if (inBg && outcome.reply.isNotEmpty) {
        unawaited(_bridge.updateOverlayState(
          state: 'speaking',
          text: outcome.reply,
          autoHideMs: 2500,
        ));
      }
    } catch (e) {
      if (inBg) {
        unawaited(_bridge.updateOverlayState(state: 'error', text: 'Error handling command', autoHideMs: 2500));
      }
    } finally {
      audio16k.fillRange(0, audio16k.length, 0);
      if (inBg) {
        // Strictly shed heavy ASR/LLM/TTS/Speaker isolates in background so
        // ColorOS Athena o-kill(40) never kills the armed KWS service (~15 MB).
        await LocalLlmService.instance.unload();
        await releaseIdleModels();
      }
      if (!_awaitingCallReply && gen == _turnGeneration) {
        _turnStartedInBg = false;
        _processingTurn = false;
        audioEnergy.value = 0.0;
        if (isArmed.value) {
          if (!cancelledSilently) {
            final gapMs = _tts.chimeOnlyReplies.value ? 350 : 1200;
            await Future<void>.delayed(Duration(milliseconds: gapMs));
          }
          if (isArmed.value && !_processingTurn) {
            holoState.value = AssistantHoloState.listening;
            statusText.value = 'Armed · say "Hey Jarvis"';
            if (appInBackground) {
              unawaited(_updateBgNotification('NORYX is armed', 'Say "Hey Jarvis" — works offline'));
            }
          }
        }
      }
    }
  }

  Future<void> _processCallConfirmationAudio(Float32List audio16k) async {
    try {
      final pending = pendingCall.value;
      if (pending == null) return;
      if (await _bridge.isDeviceLocked()) {
        await resolvePendingCall(confirmed: false);
        statusText.value = _lockedActionMessage;
        lastReply.value = _lockedActionMessage;
        await _speakGuarded(_lockedActionMessage);
        return;
      }
      final enrolled = await _ownerVoice.hasEnrolledProfile();
      if (requireOwnerVoice && enrolled) {
        final check = await _ownerVoice.verifyAudio(audio16k);
        if (!check.accepted) {
          pendingCall.value = null;
          await _router.cancelCall(pending.request, principal: ActionPrincipal.interactiveUi);
          final shouldSpeak = check.score > 0;
          final msg = shouldSpeak
              ? 'Owner voice not recognized. Call cancelled.'
              : 'No reply heard. Call cancelled.';
          statusText.value = msg;
          lastReply.value = '';
          holoState.value = AssistantHoloState.error;
          _applyQuietWakeCooldown();
          if (shouldSpeak) {
            await _speakGuarded(msg);
          }
          await dismissOverlay();
          return;
        }
      }
      final asrFiles = await _findAsrModel();
      if (asrFiles == null) {
        await resolvePendingCall(confirmed: false);
        return;
      }
      final vadPath = await _findVadModelPath();
      final trimmed = _trimCommandAudio(audio16k);
      final answer = await _whisper.transcribe(
        descriptor: asrFiles,
        languageHint: asrLanguageHint.value,
        vadPath: vadPath,
        samples: trimmed,
      );
      final norm = ActionRouter.normalizeSpokenCommand(answer).toLowerCase();
      lastTranscript.value = answer;
      final isYes = RegExp(r'\b(?:yes|yeah|yep|yup|confirm|call|sure|ok|okay|haan|ha|karo|go ahead)\b').hasMatch(norm);
      final isNo = RegExp(r'\b(?:no|nope|cancel|stop|dont|don\x27t|nahi|mat|abort)\b').hasMatch(norm);
      if (isYes && !isNo) {
        await resolvePendingCall(confirmed: true);
      } else {
        await resolvePendingCall(confirmed: false);
      }
    } catch (e) {
      await resolvePendingCall(confirmed: false);
      statusText.value = 'Call confirmation cancelled: $e';
    } finally {
      audio16k.fillRange(0, audio16k.length, 0);
      _awaitingCallReply = false;
      _processingTurn = false;
      audioEnergy.value = 0.0;
      if (isArmed.value) {
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        if (isArmed.value && !_processingTurn) {
          holoState.value = AssistantHoloState.listening;
          statusText.value = 'Armed · say "Hey Jarvis"';
        }
      }
    }
  }

  Future<({String transcript, String reply, PendingVoiceCall? callPrompt})>
      _evaluateCommandAudio(
    Float32List audio16k, {
    required bool speakReply,
    bool isExplicitPtt = false,
    int? turnGen,
    String? precomputedTranscript,
  }) async {
    final gen = turnGen ?? _turnGeneration;
    final inBg = _turnStartedInBg || appInBackground;
    final turnWatch = Stopwatch()..start();
    var spkMs = 0;
    var asrMs = 0;
    var routerMs = 0;
    var llmTtftMs = -1;
    var llmTotalMs = 0;
    var firstTtsMs = -1;

    if (inBg) {
      unawaited(_bridge.updateOverlayState(state: 'loading', text: 'Transcribing offline…'));
    }

    // 1. Prepare ASR + optional Silero VAD & check owner enrollment
    final enrolled = await _ownerVoice.hasEnrolledProfile();
    final runOwnerCheck = requireOwnerVoice && enrolled;
    final asrFiles = await _findAsrModel();
    if (asrFiles == null && !runOwnerCheck) {
      holoState.value = AssistantHoloState.error;
      const msg = 'Offline speech recognition model is not ready yet. Open Model Manager to verify bundled models.';
      statusText.value = msg;
      lastReply.value = msg;
      if (inBg) {
        unawaited(_bridge.updateOverlayState(state: 'error', text: 'ASR model missing', autoHideMs: 2500));
      }
      if (speakReply && isExplicitPtt) await _speakGuarded(msg);
      return (transcript: '', reply: msg, callPrompt: null);
    }

    final trimmed = _trimCommandAudio(audio16k);
    if (trimmed.length < _sampleRate ~/ 4) {
      if (!isExplicitPtt) {
        // Silent/false wake: return cleanly to Armed without loop-speaking.
        _applyQuietWakeCooldown();
        lastReply.value = '';
        holoState.value = isArmed.value ? AssistantHoloState.listening : AssistantHoloState.idle;
        statusText.value = isArmed.value ? 'Armed · say "Hey Jarvis"' : 'Stopped · microphone off';
        return (transcript: '', reply: '', callPrompt: null);
      }
      holoState.value = AssistantHoloState.error;
      const msg = 'I didn’t hear anything. Try speaking a bit louder.';
      statusText.value = msg;
      lastReply.value = msg;
      if (speakReply) await _speakGuarded(msg);
      return (transcript: '', reply: msg, callPrompt: null);
    }

    // 2. Run Owner Voice Verification AND Offline ASR IN PARALLEL to hide
    //    speaker-embedding latency behind transcription. SECURITY INVARIANT:
    //    both futures finish and any failed owner check STILL aborts before
    //    ActionRouter or the LLM ever receives the transcript.
    holoState.value = runOwnerCheck
        ? AssistantHoloState.verifyingOwner
        : AssistantHoloState.recognisingSpeech;
    statusText.value = runOwnerCheck ? 'Listening & verifying voice…' : 'Transcribing offline…';

    Future<SpeakerVerificationResult>? ownerFuture;
    if (runOwnerCheck) {
      final sw = Stopwatch()..start();
      ownerFuture = _ownerVoice.verifyAudio(audio16k).whenComplete(() {
        sw.stop();
        spkMs = sw.elapsedMilliseconds;
      });
    }

    Future<String>? asrFuture;
    if (precomputedTranscript != null) {
      asrFuture = Future<String>.value(precomputedTranscript);
    } else if (asrFiles != null) {
      final vadPath = await _findVadModelPath();
      final sw = Stopwatch()..start();
      asrFuture = _whisper
          .transcribe(
            descriptor: asrFiles,
            languageHint: asrLanguageHint.value,
            vadPath: vadPath,
            samples: trimmed,
          )
          .whenComplete(() {
            sw.stop();
            asrMs = sw.elapsedMilliseconds;
          });
    }

    if (ownerFuture != null) {
      final check = await ownerFuture;
      unawaited(_bridge.logVoiceDiag(
        'owner_verify accepted=${check.accepted} score=${check.score.toStringAsFixed(3)} th=${check.threshold.toStringAsFixed(2)} voiced=${check.voicedSeconds.toStringAsFixed(2)}s ms=$spkMs',
      ));
      if (!check.accepted) {
        // Wait briefly for in-flight decode cleanup without using its output.
        if (asrFuture != null) {
          unawaited(asrFuture.catchError((_) => ''));
        }
        final speakOwnerErr = shouldSpeakOwnerFailure(
          speakReply: speakReply,
          isExplicitPtt: isExplicitPtt,
          score: check.score,
        );
        // If score <= 0 on a wake-triggered turn (not enough speech / silence),
        // cancel quietly back to Armed so it NEVER loops speaking aloud.
        if (check.score <= 0 && !isExplicitPtt) {
          _applyQuietWakeCooldown();
          lastReply.value = '';
          holoState.value = isArmed.value ? AssistantHoloState.listening : AssistantHoloState.idle;
          statusText.value = isArmed.value ? 'Armed · say "Hey Jarvis"' : check.reason;
          return (transcript: '', reply: '', callPrompt: null);
        }
        holoState.value = AssistantHoloState.error;
        final msg = check.score <= 0
            ? check.reason
            : 'I didn’t recognize your voice.';
        statusText.value = msg;
        lastReply.value = '';
        if (speakOwnerErr) {
          await _speakGuarded(msg);
        } else {
          _applyQuietWakeCooldown();
        }
        return (transcript: '', reply: msg, callPrompt: null);
      }
    }

    if (asrFuture == null) {
      holoState.value = AssistantHoloState.error;
      const msg = 'Offline speech recognition model is not ready yet. Open Model Manager to verify bundled models.';
      statusText.value = msg;
      lastReply.value = msg;
      if (speakReply && isExplicitPtt) await _speakGuarded(msg);
      return (transcript: '', reply: msg, callPrompt: null);
    }

    final rawTranscript = await asrFuture;
    // Strictly sequence heavy isolates in background: ASR -> unload BEFORE
    // LLM load or TTS synth so peak RSS stays well below ColorOS o-kill.
    if (inBg) {
      await _whisper.unload();
      await _ownerVoice.releaseIdleModels();
    } else if (runOwnerCheck) {
      unawaited(_ownerVoice.releaseIdleModels());
    }
    if (gen != _turnGeneration) {
      return (transcript: '', reply: '', callPrompt: null);
    }
    final transcript = ActionRouter.normalizeSpokenCommand(rawTranscript);
    lastTranscript.value = rawTranscript.trim();
    if (inBg && transcript.isNotEmpty) {
      unawaited(_updateBgNotification('NORYX heard', rawTranscript.trim()));
      unawaited(_bridge.updateOverlayState(state: 'thinking', text: 'Thinking…'));
    }
    if (transcript.isEmpty) {
      if (!isExplicitPtt) {
        _applyQuietWakeCooldown();
        lastReply.value = '';
        holoState.value = isArmed.value ? AssistantHoloState.listening : AssistantHoloState.idle;
        statusText.value = isArmed.value ? 'Armed · say "Hey Jarvis"' : 'Stopped · microphone off';
        return (transcript: '', reply: '', callPrompt: null);
      }
      holoState.value = AssistantHoloState.error;
      const msg = 'Sorry, I didn’t catch that.';
      statusText.value = msg;
      lastReply.value = '';
      var emptyTtsMs = 0;
      if (speakReply) {
        final ttsSw = Stopwatch()..start();
        await _speakGuarded(msg, chime: NoryxChimeKind.error);
        emptyTtsMs = ttsSw.elapsedMilliseconds;
      }
      _recordPerfSummary(
        asrMs: asrMs,
        llmTotalMs: 0,
        ttsMs: emptyTtsMs,
        speakReply: speakReply,
      );
      return (transcript: '', reply: msg, callPrompt: null);
    }

    // 2b. Verbal self-shutdown ("close yourself", "close Jarvis", "stop listening")
    if (isSelfShutdownCommand(transcript)) {
      const bye = 'Closed · microphone off';
      lastReply.value = bye;
      statusText.value = bye;
      holoState.value = AssistantHoloState.idle;
      if (inBg) {
        unawaited(_bridge.updateOverlayState(state: 'speaking', text: bye, autoHideMs: 1800));
        unawaited(_bridge.cancelWakeNotification());
      }
      if (speakReply) {
        await _speakGuarded('Closing now.', chime: NoryxChimeKind.error);
      }
      unawaited(stop(userInitiated: true));
      return (transcript: rawTranscript.trim(), reply: bye, callPrompt: null);
    }

    // 3. Enforce lock-screen protected action gate, then execute instant
    //    normalized local action OR run Qwen2.5 -> unload (bg) -> TTS!
    holoState.value = AssistantHoloState.executing;
    statusText.value = 'Processing: "$transcript"';
    final isLocked = await _bridge.isDeviceLocked();
    if (gen != _turnGeneration) {
      return (transcript: '', reply: '', callPrompt: null);
    }
    if (isLocked && isProtectedWhileLocked(transcript)) {
      pendingCall.value = null;
      _awaitingCallReply = false;
      const lockedReply = _lockedActionMessage;
      lastReply.value = lockedReply;
      holoState.value = AssistantHoloState.speaking;
      statusText.value = lockedReply;
      if (inBg) {
        unawaited(_bridge.updateOverlayState(
          state: 'speaking',
          text: lockedReply,
          autoHideMs: 2500,
        ));
      }
      if (speakReply) {
        final ttsSw = Stopwatch()..start();
        await _speakGuarded(lockedReply, chime: NoryxChimeKind.error);
        firstTtsMs = ttsSw.elapsedMilliseconds;
      }
      turnWatch.stop();
      _recordPerfSummary(
        asrMs: asrMs,
        llmTotalMs: 0,
        ttsMs: firstTtsMs >= 0 ? firstTtsMs : _tts.lastSynthMs.value,
        speakReply: speakReply,
      );
      return (transcript: rawTranscript.trim(), reply: lockedReply, callPrompt: null);
    }

    ActionResult routed;
    final routerSw = Stopwatch()..start();
    if (isLocked && !isSafeLockedCommand(transcript)) {
      // Unknown/general utterance while locked: defer to LLM intent classifier
      // so harmless chat answers still work while any protected intent is blocked.
      routed = const ActionResult(message: '', handled: false);
    } else {
      final handsFreeQuickCall =
          await LocalRuntimePreferences.instance.readHandsFreeQuickCall();
      routed = await _router.execute(
        transcript,
        principal: ActionPrincipal.interactiveUi,
        allowInstantSavedDirectCall: !isLocked && handsFreeQuickCall,
      );
    }
    routerSw.stop();
    routerMs = routerSw.elapsedMilliseconds;

    if (routed.requiresCallConfirmation && routed.callConfirmation != null) {
      final first = routed.callConfirmation!.contacts.first;
      final prompt = PendingVoiceCall(
        request: routed.callConfirmation!,
        selected: first,
        directCallEligible: routed.directCallEligible,
      );
      pendingCall.value = prompt;
      lastReply.value = routed.message;
      holoState.value = AssistantHoloState.speaking;
      statusText.value = routed.message;
      if (speakReply) {
        final ttsSw = Stopwatch()..start();
        await _speakGuarded(routed.message);
        firstTtsMs = ttsSw.elapsedMilliseconds;
      }
      turnWatch.stop();
      _recordPerfSummary(
        asrMs: asrMs,
        llmTotalMs: 0,
        ttsMs: firstTtsMs >= 0 ? firstTtsMs : _tts.lastSynthMs.value,
        speakReply: speakReply,
      );
      return (transcript: rawTranscript.trim(), reply: routed.message, callPrompt: prompt);
    }

    String reply;
    if (routed.handled) {
      pendingCall.value = null;
      _awaitingCallReply = false;
      reply = routed.message;
      lastReply.value = reply;
      holoState.value = AssistantHoloState.speaking;
      statusText.value = reply;
      if (inBg) {
        unawaited(_bridge.updateOverlayState(state: 'speaking', text: reply));
      }
      if (speakReply) {
        final ttsSw = Stopwatch()..start();
        await _speakGuarded(reply);
        firstTtsMs = ttsSw.elapsedMilliseconds;
      }
    } else {
      final selectedLlm = await LocalRuntimePreferences.instance.readSelectedModelPath();
      if (selectedLlm == null) {
        reply = isLocked
            ? _lockedActionMessage
            : 'No local LLM connected. Open Model Manager to load the bundled NORYX Qwen2.5 0.5B model.';
        lastReply.value = reply;
        holoState.value = AssistantHoloState.speaking;
        statusText.value = reply;
        if (inBg) {
          unawaited(_bridge.updateOverlayState(state: 'speaking', text: reply));
        }
        if (speakReply) {
          final ttsSw = Stopwatch()..start();
          await _speakGuarded(reply);
          firstTtsMs = ttsSw.elapsedMilliseconds;
        }
      } else {
        holoState.value = AssistantHoloState.interpretingCommand;
        statusText.value = 'Thinking locally…';
        if (inBg) {
          unawaited(_bridge.updateOverlayState(state: 'thinking', text: 'Thinking locally…'));
        }
        final llmSw = Stopwatch()..start();
        if (LocalLlmService.instance.activePath != selectedLlm) {
          await LocalLlmService.instance.load(selectedLlm);
        }

        if (LocalLlmService.instance.isFinetunedStructuredModel) {
          // Finetuned 27-intent structured model: NEVER display or speak raw
          // JSON or `thought`. Stream only the extracted `reply` preview and
          // speak strictly the executor-verified reply after safety gating.
          final liveJson = StringBuffer();
          final rawOutput = await LocalLlmService.instance.generate(
            transcript,
            maxTokensOverride: 160,
            conciseVoiceMode: true,
            onToken: (tok) {
              if (llmTtftMs < 0) llmTtftMs = llmSw.elapsedMilliseconds;
              liveJson.write(tok);
              final rawSoFar = liveJson.toString();
              if (!RegExp(r'"intent"\s*:\s*"chat_local"').hasMatch(rawSoFar)) {
                return;
              }
              final partial = NoryxModelResponse.extractPartialReply(rawSoFar);
              if (partial != null) {
                final cleanPartial = sanitizeSpokenReply(partial);
                if (cleanPartial.isNotEmpty) {
                  lastReply.value = cleanPartial;
                  statusText.value = cleanPartial;
                }
              }
            },
          );
          llmSw.stop();
          llmTotalMs = llmSw.elapsedMilliseconds;
          if (inBg) {
            await LocalLlmService.instance.unload();
          }
          if (gen != _turnGeneration) {
            return (transcript: '', reply: '', callPrompt: null);
          }

          final parsed = NoryxModelResponse.parse(rawOutput);
          if (isLocked && !isAllowedLockedIntent(parsed.intent)) {
            pendingCall.value = null;
            _awaitingCallReply = false;
            reply = _lockedActionMessage;
            lastReply.value = reply;
            holoState.value = AssistantHoloState.speaking;
            statusText.value = reply;
            if (inBg) {
              unawaited(_bridge.updateOverlayState(state: 'speaking', text: reply, autoHideMs: 2500));
            }
            if (speakReply) {
              final ttsSw = Stopwatch()..start();
              await _speakGuarded(reply);
              firstTtsMs = ttsSw.elapsedMilliseconds;
            }
            turnWatch.stop();
            _recordPerfSummary(
              asrMs: asrMs,
              llmTotalMs: llmTotalMs,
              ttsMs: firstTtsMs >= 0 ? firstTtsMs : _tts.lastSynthMs.value,
              speakReply: speakReply,
            );
            return (transcript: rawTranscript.trim(), reply: reply, callPrompt: null);
          }

          final executed = await _intentExecutor.executeResponse(
            parsed,
            principal: ActionPrincipal.interactiveUi,
          );
          reply = executed.reply;

          if (executed.requiresCallConfirmation && executed.callConfirmation != null) {
            final first = executed.callConfirmation!.contacts.first;
            final prompt = PendingVoiceCall(
              request: executed.callConfirmation!,
              selected: first,
              directCallEligible: executed.directCallEligible,
            );
            pendingCall.value = prompt;
            lastReply.value = reply;
            holoState.value = AssistantHoloState.speaking;
            statusText.value = reply;
            if (inBg) {
              unawaited(_bridge.updateOverlayState(state: 'speaking', text: reply));
            }
            if (speakReply) {
              final ttsSw = Stopwatch()..start();
              await _speakGuarded(reply);
              firstTtsMs = ttsSw.elapsedMilliseconds;
            }
            turnWatch.stop();
            _recordPerfSummary(
              asrMs: asrMs,
              llmTotalMs: llmTotalMs,
              ttsMs: firstTtsMs >= 0 ? firstTtsMs : _tts.lastSynthMs.value,
              speakReply: speakReply,
            );
            debugPrint(
              'NORYX-PERF asr=${asrMs}ms spk=${spkMs}ms router=${routerMs}ms '
              'llm_ttft=${llmTtftMs}ms llm_total=${llmTotalMs}ms tts_first=${firstTtsMs}ms '
              'turn_total=${turnWatch.elapsedMilliseconds}ms intent=${parsed.intent}',
            );
            return (transcript: rawTranscript.trim(), reply: reply, callPrompt: prompt);
          }

          lastReply.value = reply;
          holoState.value = AssistantHoloState.speaking;
          statusText.value = reply;
          if (inBg) {
            unawaited(_bridge.updateOverlayState(state: 'speaking', text: reply));
          }
          if (speakReply) {
            final ttsSw = Stopwatch()..start();
            await _speakGuarded(reply);
            firstTtsMs = ttsSw.elapsedMilliseconds;
          }
        } else {
          // Sentence-by-sentence streaming TTS queue (foreground only); in
          // background strictly unload LLM before starting TTS so RSS stays low.
          final liveText = StringBuffer();
          final sentenceBuf = StringBuffer();
          Future<void> ttsChain = Future<void>.value();
          var queuedAnySpeech = false;
          void enqueueSentence(String rawChunk, {bool force = false}) {
            if (!speakReply || !_tts.voiceRepliesEnabled.value) return;
            final chunk = sanitizeSpokenReply(rawChunk);
            if (chunk.isEmpty) return;
            if (!force && chunk.length < 16) return;
            queuedAnySpeech = true;
            ttsChain = ttsChain.then((_) async {
              if (firstTtsMs < 0) firstTtsMs = turnWatch.elapsedMilliseconds;
              holoState.value = AssistantHoloState.speaking;
              await _speakGuarded(chunk);
            }).catchError((_) {});
          }

          final rawReply = await LocalLlmService.instance.generate(
            transcript,
            maxTokensOverride: 96,
            conciseVoiceMode: true,
            onToken: (tok) {
              if (llmTtftMs < 0) llmTtftMs = llmSw.elapsedMilliseconds;
              liveText.write(tok);
              sentenceBuf.write(tok);
              final current = sanitizeSpokenReply(liveText.toString());
              if (current.isNotEmpty) {
                lastReply.value = current;
                statusText.value = current;
              }
              if (!inBg) {
                final pending = sentenceBuf.toString();
                final match = RegExp(r'^(.+?[.!?\n])(?:\s+|$)', dotAll: true).firstMatch(pending);
                if (match != null && match.group(1)!.trim().length >= 16) {
                  final chunk = match.group(1)!;
                  sentenceBuf
                    ..clear()
                    ..write(pending.substring(match.end));
                  enqueueSentence(chunk);
                }
              }
            },
          );
          llmSw.stop();
          llmTotalMs = llmSw.elapsedMilliseconds;
          if (inBg) {
            await LocalLlmService.instance.unload();
          }
          if (gen != _turnGeneration) {
            return (transcript: '', reply: '', callPrompt: null);
          }
          reply = sanitizeSpokenReply(rawReply);
          lastReply.value = reply;
          statusText.value = reply;
          if (inBg) {
            unawaited(_bridge.updateOverlayState(state: 'speaking', text: reply));
            if (speakReply && reply.isNotEmpty) {
              final ttsSw = Stopwatch()..start();
              await _speakGuarded(reply);
              firstTtsMs = ttsSw.elapsedMilliseconds;
            }
          } else {
            final tail = sentenceBuf.toString().trim();
            if (tail.isNotEmpty) {
              enqueueSentence(tail, force: true);
            } else if (!queuedAnySpeech && speakReply) {
              enqueueSentence(reply, force: true);
            }
            await ttsChain;
          }
        }
      }
    }

    turnWatch.stop();
    _recordPerfSummary(
      asrMs: asrMs,
      llmTotalMs: llmTotalMs,
      ttsMs: firstTtsMs >= 0 ? firstTtsMs : _tts.lastSynthMs.value,
      speakReply: speakReply,
    );
    debugPrint(
      'NORYX-PERF asr=${asrMs}ms spk=${spkMs}ms router=${routerMs}ms '
      'llm_ttft=${llmTtftMs}ms llm_total=${llmTotalMs}ms tts_first=${firstTtsMs}ms '
      'turn_total=${turnWatch.elapsedMilliseconds}ms',
    );
    return (transcript: rawTranscript.trim(), reply: reply, callPrompt: null);
  }

  /// Publishes a non-PII single-line latency summary for the wake overlay UI.
  void _recordPerfSummary({
    required int asrMs,
    required int llmTotalMs,
    required int ttsMs,
    required bool speakReply,
  }) {
    final parts = <String>[];
    if (asrMs > 0) parts.add('ASR ${asrMs}ms');
    if (llmTotalMs > 0) parts.add('LLM ${llmTotalMs}ms');
    if (speakReply) {
      parts.add('TTS ${ttsMs}ms');
      final engine = _tts.activeEngineLabel.value.trim();
      if (engine.isNotEmpty) parts.add(engine);
    }
    lastPerfSummary.value = parts.join(' · ');
  }

  /// Gentle silence trim keeping a 250 ms head/tail pad so short words like
  /// "call mummy" or "yes" are never clipped before ASR decoding.
  static Float32List _trimCommandAudio(Float32List audio) {
    final core = OwnerVoiceService.energyTrim(audio, frame: 320, rmsFloor: 0.004);
    if (core.isEmpty) return audio;
    const pad = 4000; // 250 ms at 16 kHz
    final out = Float32List(core.length + pad * 2);
    out.setRange(pad, pad + core.length, core);
    return out;
  }

  Future<_AsrDescriptor?> _findAsrModel() async {
    final support = await getApplicationSupportDirectory();
    final asrRoot = Directory(p.join(support.path, 'models', 'asr'));
    if (!await asrRoot.exists()) return null;
    final selectedId = await LocalRuntimePreferences.instance.readSelectedRoleModel(ModelRole.asr);
    final dirs = asrRoot.listSync(followLinks: false).whereType<Directory>().toList();
    if (selectedId != null) {
      dirs.sort((a, b) => p.basename(a.path) == selectedId ? -1 : p.basename(b.path) == selectedId ? 1 : 0);
    }
    for (final dir in dirs) {
      final id = p.basename(dir.path);
      final files = dir.listSync(followLinks: false).whereType<File>().toList();
      // 1. Moonshine Tiny/Base (.ort variable-length encoder — fastest EN)
      final msEnc = files.where((f) => p.basename(f.path) == 'encoder_model.ort').firstOrNull;
      final msDec = files.where((f) => p.basename(f.path) == 'decoder_model_merged.ort').firstOrNull;
      final plainTok = files.where((f) => p.basename(f.path) == 'tokens.txt').firstOrNull;
      if (msEnc != null && msDec != null && plainTok != null) {
        return _AsrDescriptor(
          kind: 'moonshine',
          id: id,
          encoder: msEnc.path,
          decoder: msDec.path,
          tokens: plainTok.path,
        );
      }
      // 2. SenseVoice INT8 (non-autoregressive — ~10x faster than Whisper)
      final svModel = files.where((f) => p.basename(f.path) == 'model.int8.onnx').firstOrNull;
      if (svModel != null && plainTok != null) {
        return _AsrDescriptor(
          kind: 'sensevoice',
          id: id,
          encoder: '',
          model: svModel.path,
          tokens: plainTok.path,
        );
      }
      // 3. Whisper Tiny/Base INT8 (Hindi / Marathi / Hinglish / EN)
      final enc = files.where((f) => p.basename(f.path).endsWith('-encoder.int8.onnx')).firstOrNull;
      final dec = files.where((f) => p.basename(f.path).endsWith('-decoder.int8.onnx')).firstOrNull;
      final tok = files.where((f) => p.basename(f.path).endsWith('-tokens.txt')).firstOrNull;
      if (enc != null && dec != null && tok != null) {
        return _AsrDescriptor(
          kind: 'whisper',
          id: id,
          encoder: enc.path,
          decoder: dec.path,
          tokens: tok.path,
        );
      }
    }
    return null;
  }

  Future<String> _findVadModelPath() async {
    final support = await getApplicationSupportDirectory();
    final vadRoot = Directory(p.join(support.path, 'models', 'vad'));
    if (!await vadRoot.exists()) return '';
    final preferred = await LocalRuntimePreferences.instance.readSelectedRoleModel(ModelRole.vad);
    final files = vadRoot.listSync(followLinks: false).whereType<File>().where((f) {
      final n = p.basename(f.path).toLowerCase();
      return n.endsWith('.onnx') && n.contains('silero');
    }).toList();
    if (files.isEmpty) return '';
    if (preferred != null) {
      files.sort((a, b) {
        final am = p.basename(a.path).contains(preferred) ? 0 : 1;
        final bm = p.basename(b.path).contains(preferred) ? 0 : 1;
        return am.compareTo(bm);
      });
    }
    return files.first.path;
  }

  Future<void> dismissOverlay() async {
    unawaited(_bridge.logVoiceDiag('dismissOverlay'));
    overlayOpen.value = false;
    unawaited(_bridge.hideWakeOverlay());
    try { await _bridge.dismissWakeOverlay(); } catch (_) {}
  }

  Future<void> stop({
    bool userInitiated = true,
    String? errorCode,
    String? errorMessage,
  }) {
    final active = _activeStopFuture;
    if (active != null) return active;
    final op = _stopInternal(
      userInitiated: userInitiated,
      clearArmedPref: userInitiated,
      leaveStateDisarmed: userInitiated,
      errorCode: errorCode,
      errorMessage: errorMessage,
    );
    _activeStopFuture = op;
    return op.whenComplete(() {
      if (identical(_activeStopFuture, op)) _activeStopFuture = null;
    });
  }

  Future<void> _stopInternal({
    required bool userInitiated,
    required bool clearArmedPref,
    required bool leaveStateDisarmed,
    String? errorCode,
    String? errorMessage,
  }) async {
    _turnGeneration++;
    _diagTimer?.cancel();
    _diagTimer = null;
    armState.value = VoiceArmState.stopping;
    final currentWorker = _kwsWorker;
    if (currentWorker != null) {
      _lastProcessedByKws = currentWorker.framesProcessedByKws;
      _lastWakeHits = currentWorker.wakeHits;
    }
    if (!(_armCapturingCompleter?.isCompleted ?? true)) {
      _armCapturingCompleter!.completeError(StateError('STOPPED'));
    }
    if (!(_armFirstFrameCompleter?.isCompleted ?? true)) {
      _armFirstFrameCompleter!.completeError(StateError('STOPPED'));
    }
    isArmed.value = false;
    _capturingCommand = false;
    _capturingEnrollmentSample = false;
    _activeSampleCallback = null;
    _awaitingCallReply = false;
    _processingTurn = false;
    _turnStartedInBg = false;
    _armedFrameCount = 0;
    _overflowTimestamps.clear();
    pendingCall.value = null;
    _wakeSegActive = false;
    _wakeSegVoicedStreak = 0;
    _wakeSegBuffer.clear();
    _cmdBuffer.clear();
    _preRollBuffer.clear();
    audioEnergy.value = 0.0;
    diagSnapshot.value = _buildDiagSnapshot();

    final captureId = _activeCaptureId;
    _activeCaptureId = null;
    if (captureId != null) {
      final ack = Completer<void>();
      _stopAckCaptureId = captureId;
      _stopAckCompleter = ack;
      try {
        await _bridge
            .stopVoiceCapture(captureId: captureId)
            .timeout(const Duration(seconds: 3));
        // Wait for the actual AudioRecord reader exit ack before cancelling
        // _audioSub so retry #2 never races CAPTURE_STOP_IN_PROGRESS.
        if (_audioSub != null && !ack.isCompleted) {
          try {
            await ack.future.timeout(const Duration(seconds: 2));
          } catch (_) {}
        }
      } catch (_) {}
      if (identical(_stopAckCompleter, ack)) {
        _stopAckCompleter = null;
        _stopAckCaptureId = null;
      }
      _lastTempCaptureStoppedAt = DateTime.now();
    }
    await _tts.stop();
    await _whisper.unload();
    await _tts.releaseIdleModels();
    await _ownerVoice.releaseIdleModels();
    await _audioSub?.cancel();
    _audioSub = null;
    await _kwsSub?.cancel();
    _kwsSub = null;
    final worker = _kwsWorker;
    _kwsWorker = null;
    try { await worker?.dispose(); } catch (_) {}
    final lease = _kwsLease;
    _kwsLease = null;
    try { await lease?.close(); } catch (_) {}
    await dismissOverlay();

    if (clearArmedPref) {
      unawaited(_bridge.setArmedPref(false));
    }
    if (userInitiated || leaveStateDisarmed) {
      armState.value = VoiceArmState.disarmed;
      armErrorCode.value = '';
      armErrorMessage.value = '';
      holoState.value = AssistantHoloState.idle;
      statusText.value = 'Stopped · microphone off';
    } else {
      final code = errorCode ?? 'CAPTURE_STOPPED';
      final msg = errorMessage ?? 'Microphone stopped unexpectedly. Tap Re-arm.';
      armState.value = VoiceArmState.error;
      armErrorCode.value = code;
      armErrorMessage.value = msg;
      holoState.value = AssistantHoloState.error;
      statusText.value = msg;
      if (appInBackground) {
        unawaited(_bridge.showRearmNotification(msg));
      }
    }
    diagSnapshot.value = _buildDiagSnapshot();
  }
}
