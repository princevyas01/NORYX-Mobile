import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../models/noryx_state.dart';
import '../models/voice_audio_frame.dart';
import '../../features/holo/noryx_holo_controller.dart';
import 'action_router.dart';
import 'action_security_service.dart';
import 'android_bridge.dart';
import 'local_llm_service.dart';
import 'local_runtime_preferences.dart';
import 'model_store.dart';
import 'noryx_tts_service.dart';
import 'owner_voice_service.dart';
import 'pcm16_decoder.dart';
import 'sherpa_kws_worker.dart';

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

/// Reusable isolate holding a loaded Whisper ONNX recognizer with bounded idle
/// auto-unload so consecutive commands & call confirmations respond fast without
/// keeping Whisper resident when idle.
class _WarmWhisperWorker {
  Isolate? _isolate;
  SendPort? _commands;
  ReceivePort? _events;
  StreamSubscription<Object?>? _eventSub;
  Completer<void>? _ready;
  Completer<String>? _pendingDecode;
  String? _loadedKey;
  Timer? _idleTimer;
  static const Duration _idleUnloadAfter = Duration(seconds: 45);

  bool get isLoaded => _isolate != null && _commands != null;

  Future<String> transcribe({
    required String encoder,
    required String decoder,
    required String tokens,
    required Float32List samples,
  }) async {
    _idleTimer?.cancel();
    final key = '$encoder|$decoder|$tokens';
    if (_loadedKey != key || !isLoaded) {
      await unload();
      await _spawn(encoder: encoder, decoder: decoder, tokens: tokens, key: key);
    }
    final cmd = _commands;
    if (cmd == null) {
      throw StateError('Whisper worker failed to initialize.');
    }
    final completer = Completer<String>();
    _pendingDecode = completer;
    cmd.send({'type': 'decode', 'samples': samples});
    try {
      return await completer.future.timeout(const Duration(seconds: 45));
    } finally {
      _pendingDecode = null;
      _idleTimer?.cancel();
      _idleTimer = Timer(_idleUnloadAfter, () {
        unawaited(unload());
      });
    }
  }

  Future<void> _spawn({
    required String encoder,
    required String decoder,
    required String tokens,
    required String key,
  }) async {
    final events = ReceivePort();
    _events = events;
    _ready = Completer<void>();
    _eventSub = events.listen((msg) {
      if (msg == null) {
        if (!(_ready?.isCompleted ?? true)) {
          _ready!.completeError(StateError('Whisper isolate exited unexpectedly.'));
        }
        if (!(_pendingDecode?.isCompleted ?? true)) {
          _pendingDecode!.completeError(StateError('Whisper isolate exited during transcription.'));
        }
        return;
      }
      if (msg is List && msg.length >= 2) {
        final err = StateError('Whisper isolate error: ${msg.join(' ')}');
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
          final err = StateError('${msg['message'] ?? 'Whisper error'}');
          if (!(_ready?.isCompleted ?? true)) {
            _ready!.completeError(err);
          } else if (!(_pendingDecode?.isCompleted ?? true)) {
            _pendingDecode!.completeError(err);
          }
          break;
      }
    });
    _isolate = await Isolate.spawn<Map<String, Object?>>(
      _whisperWorkerMain,
      {
        'events': events.sendPort,
        'encoder': encoder,
        'decoder': decoder,
        'tokens': tokens,
      },
      onError: events.sendPort,
      onExit: events.sendPort,
      debugName: 'NORYX-Whisper',
    );
    await _ready!.future.timeout(const Duration(seconds: 30));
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
    if (!(_pendingDecode?.isCompleted ?? true)) {
      _pendingDecode!.completeError(StateError('Whisper unloaded.'));
    }
    _pendingDecode = null;
    _ready = null;
  }
}

Future<void> _whisperWorkerMain(Map<String, Object?> args) async {
  final events = args['events'] as SendPort;
  final commands = ReceivePort();
  sherpa.OfflineRecognizer? recognizer;
  try {
    await sherpa.initBindingsAsync();
    recognizer = sherpa.OfflineRecognizer(
      sherpa.OfflineRecognizerConfig(
        model: sherpa.OfflineModelConfig(
          whisper: sherpa.OfflineWhisperModelConfig(
            encoder: args['encoder']! as String,
            decoder: args['decoder']! as String,
            language: '',
            task: 'transcribe',
          ),
          tokens: args['tokens']! as String,
          modelType: 'whisper',
          numThreads: 4,
          provider: 'cpu',
        ),
      ),
    );
    events.send({'type': 'ready', 'commandPort': commands.sendPort});
    await for (final msg in commands) {
      if (msg == 'stop') break;
      if (msg is! Map || msg['type'] != 'decode') continue;
      final samples = msg['samples'];
      if (samples is! Float32List || samples.isEmpty) {
        events.send({'type': 'result', 'text': ''});
        continue;
      }
      final stream = recognizer.createStream();
      try {
        stream.acceptWaveform(samples: samples, sampleRate: 16000);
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
    try { recognizer?.free(); } catch (_) {}
    commands.close();
  }
}

/// End-to-end user-armed local voice assistant loop:
///   STOPPED -> ARMED (tiny KWS only, Hey NORYX) ->
///   WAKE_DETECTED (lock-screen golden particle entity!) ->
///   CAPTURING_COMMAND (up to 6s, auto-stops on silence) ->
///   VERIFYING_OWNER (real WeSpeaker/3D-Speaker ONNX cosine match if enrolled) ->
///   RECOGNISING_SPEECH (warm Whisper Tiny/Base int8 offline ASR w/ 45s idle unload) ->
///   EXECUTING (smart normalized ActionRouter, Quick Contacts FIRST, or local Qwen2.5 LLM) ->
///   [IF CALL: verbal "Yes / No" confirmation -> direct ACTION_CALL when permitted!] ->
///   SPEAKING (Kokoro/Piper + bundled lexicon-en-us.txt, or strictly-offline Android TTS fallback) ->
///   ARMED (with echo suppression cooldown so NORYX never wakes on its own voice!).
class NoryxVoiceAssistantService {
  NoryxVoiceAssistantService._();
  static final instance = NoryxVoiceAssistantService._();

  final AndroidBridge _bridge = AndroidBridge();
  final OwnerVoiceService _ownerVoice = OwnerVoiceService.instance;
  final NoryxTtsService _tts = NoryxTtsService.instance;
  final ActionRouter _router = ActionRouter();
  final _WarmWhisperWorker _whisper = _WarmWhisperWorker();

  final ValueNotifier<AssistantHoloState> holoState =
      ValueNotifier<AssistantHoloState>(AssistantHoloState.idle);
  final ValueNotifier<bool> isArmed = ValueNotifier<bool>(false);
  final ValueNotifier<bool> overlayOpen = ValueNotifier<bool>(false);
  final ValueNotifier<double> audioEnergy = ValueNotifier<double>(0.0);
  final ValueNotifier<String> statusText =
      ValueNotifier<String>('Stopped · microphone off');
  final ValueNotifier<String> lastTranscript = ValueNotifier<String>('');
  final ValueNotifier<String> lastReply = ValueNotifier<String>('');
  final ValueNotifier<PendingVoiceCall?> pendingCall = ValueNotifier<PendingVoiceCall?>(null);

  /// When true, unverified speakers are rejected whenever an owner profile is enrolled.
  bool requireOwnerVoice = true;

  SherpaKwsWorker? _kwsWorker;
  KwsModelPackLease? _kwsLease;
  StreamSubscription<Object?>? _audioSub;
  StreamSubscription<String>? _kwsSub;
  String? _activeCaptureId;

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

  static const int _sampleRate = 16000;
  static const int _maxCmdSamples = _sampleRate * 6;
  static const double _speechRmsThreshold = 0.011;

  /// Arms continuous user-visible foreground listening for "Hey NORYX".
  Future<void> armWakeAssistant() async {
    if (isArmed.value) return;
    final lease = await ModelStore().acquireKwsPackLease();
    final pack = lease?.pack;
    if (pack == null || lease == null) {
      await lease?.close();
      throw StateError(
        'Download "Zipformer2 GigaSpeech 3.3M (EN)" in Model Manager → Wake word first.',
      );
    }

    _kwsLease = lease;
    final worker = SherpaKwsWorker(maxOutstandingFrames: 12, stopOnWake: false);
    _kwsWorker = worker;
    try {
      await worker.start(pack);
    } catch (_) {
      _kwsWorker = null;
      _kwsLease = null;
      await worker.dispose();
      await lease.close();
      rethrow;
    }

    _armedFrameCount = 0;
    final captureId = 'wake_${DateTime.now().microsecondsSinceEpoch}';
    _activeCaptureId = captureId;

    _kwsSub = worker.detections.listen(
      (kw) => unawaited(_onWakeDetected(kw)),
      onError: (Object err) {
        statusText.value = 'Wake engine error: $err';
        unawaited(stop());
      },
    );

    _audioSub = _bridge.voiceCaptureEvents.listen(
      (event) => _onAudioEvent(event, worker, captureId),
      onError: (Object err) {
        statusText.value = 'Microphone stream error: $err';
        unawaited(stop());
      },
    );

    try {
      await _bridge.startVoiceCapture(captureId: captureId);
    } catch (_) {
      await stop();
      rethrow;
    }
    isArmed.value = true;
    holoState.value = AssistantHoloState.listening;
    statusText.value = 'Arming microphone… say "Hey NORYX"';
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
            now.difference(startedAt).inMilliseconds >= 1100 &&
            now.difference(lastSpeech).inMilliseconds >= 950) {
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
                if (stopOnSilence) {
                  statusText.value = 'Listening… speak your command';
                }
              } else if (st == 'stopped' && !sawCaptureActive && !retryStopped.isCompleted) {
                retryStopped.complete();
              }
              return;
            }
            if (type == 'error') {
              final code = '${event['code'] ?? 'AUDIO_ERROR'}';
              final msg = '${event['message'] ?? code}';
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
  Future<void> triggerManualWakeTurn() async {
    if (_processingTurn || _capturingCommand) return;
    final permitted = await _ensureMicAndNotificationPermissions();
    if (!permitted) return;
    if (isArmed.value) {
      await _onWakeDetected('PUSH_TO_TALK');
      return;
    }
    _processingTurn = true;
    lastTranscript.value = '';
    lastReply.value = '';
    overlayOpen.value = true;
    holoState.value = AssistantHoloState.capturingCommand;
    statusText.value = 'Listening… speak your command';
    try {
      final audio = await captureSingleUtterance(
        duration: const Duration(seconds: 6),
        stopOnSilence: true,
      );
      await _processCommandAudio(audio);
    } catch (e) {
      holoState.value = AssistantHoloState.error;
      statusText.value = 'Microphone error: $e';
      lastReply.value = '$e';
      _processingTurn = false;
    }
  }

  /// Captures one spoken command directly from the Assistant tab and returns
  /// the transcript + reply so ChatScreen can render it inline and speak it.
  Future<({String transcript, String reply, PendingVoiceCall? callPrompt})>
      captureAndRunChatVoiceTurn() async {
    if (_processingTurn || _capturingCommand) {
      return (transcript: '', reply: 'Already processing a voice turn.', callPrompt: null);
    }
    _processingTurn = true;
    holoState.value = AssistantHoloState.capturingCommand;
    statusText.value = 'Listening… speak now';
    try {
      final audio = await captureSingleUtterance(
        duration: const Duration(seconds: 6),
        stopOnSilence: true,
      );
      final outcome = await _evaluateCommandAudio(audio, speakReply: true);
      return outcome;
    } finally {
      _processingTurn = false;
      audioEnergy.value = 0.0;
      if (isArmed.value) {
        holoState.value = AssistantHoloState.listening;
        statusText.value = 'Armed · say "Hey NORYX"';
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
      if (st == 'capturing' && isArmed.value && !_processingTurn && !_capturingCommand) {
        statusText.value = 'Armed · mic live · say "Hey NORYX"';
      } else if (st == 'stopped' && isArmed.value) {
        unawaited(stop());
      }
      return;
    }
    if (type == 'error') {
      final code = '${event['code'] ?? 'AUDIO_ERROR'}';
      final msg = '${event['message'] ?? code}';
      statusText.value = 'Microphone error: $msg ($code)';
      holoState.value = AssistantHoloState.error;
      unawaited(stop());
      return;
    }
    if (type != 'audio') return;
    final frame = VoiceAudioFrame.fromEvent(event);
    final samples = decodePcm16Le(frame.pcm16);
    _armedFrameCount++;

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
      return;
    }

    if (_capturingCommand) {
      _cmdBuffer.addAll(samples);
      final now = DateTime.now();
      if (rms >= _speechRmsThreshold) {
        _heardSpeechInCmd = true;
        _lastSpeechAt = now;
      }
      final elapsed = _cmdStartedAt == null ? Duration.zero : now.difference(_cmdStartedAt!);
      final silenceFor = _lastSpeechAt == null ? Duration.zero : now.difference(_lastSpeechAt!);
      final maxMs = _awaitingCallReply ? 4500 : 6000;
      if (_cmdBuffer.length >= _maxCmdSamples ||
          elapsed.inMilliseconds >= maxMs ||
          (_heardSpeechInCmd && elapsed.inMilliseconds >= 950 && silenceFor.inMilliseconds >= 950)) {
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

    final suppress = _suppressKwsUntil;
    if (suppress != null && DateTime.now().isBefore(suppress)) return;

    if (!_processingTurn && worker.isRunning && worker.pendingFrames < 10) {
      try {
        worker.addPcm(samples);
      } catch (e) {
        statusText.value = 'Wake engine backpressure: $e';
      }
    }
    if (_armedFrameCount == 1 && isArmed.value && !_processingTurn) {
      statusText.value = 'Armed · mic live · say "Hey NORYX"';
    }
  }

  double _updateAudioEnergy(Float32List samples) {
    if (samples.isEmpty) return 0;
    var sumSq = 0.0;
    for (var i = 0; i < samples.length; i++) {
      sumSq += samples[i] * samples[i];
    }
    final rms = math.sqrt(sumSq / samples.length);
    audioEnergy.value = (rms * 8.0).clamp(0.0, 1.0);
    return rms;
  }

  Future<void> _onWakeDetected(String keyword) async {
    if (_processingTurn || _capturingCommand || _tts.isSpeaking.value) return;
    _processingTurn = true;
    lastTranscript.value = '';
    lastReply.value = '';
    pendingCall.value = null;
    _awaitingCallReply = false;
    holoState.value = AssistantHoloState.wakeDetected;
    statusText.value = 'Listening… say your command';
    overlayOpen.value = true;
    try {
      await _bridge.triggerWakeOverlay(label: 'Listening… say your command');
    } catch (_) {}

    _cmdBuffer.clear();
    _heardSpeechInCmd = false;
    _cmdStartedAt = DateTime.now();
    _lastSpeechAt = DateTime.now();
    _capturingCommand = true;
    holoState.value = AssistantHoloState.capturingCommand;
  }

  Future<void> _speakGuarded(String text) async {
    if (!_tts.voiceRepliesEnabled.value) return;
    final res = await _tts.speak(text);
    _suppressKwsUntil = DateTime.now().add(const Duration(milliseconds: 700));
    if (!res.spoken && res.error != null) {
      statusText.value = '${statusText.value}\n(${res.error})';
    }
  }

  Future<void> _processCommandAudio(Float32List audio16k) async {
    try {
      final outcome = await _evaluateCommandAudio(audio16k, speakReply: true);
      if (outcome.callPrompt != null && isArmed.value) {
        _awaitingCallReply = true;
        _cmdBuffer.clear();
        _heardSpeechInCmd = false;
        _cmdStartedAt = DateTime.now();
        _lastSpeechAt = DateTime.now();
        _capturingCommand = true;
        holoState.value = AssistantHoloState.capturingCommand;
        statusText.value = 'Say "Yes" to call ${outcome.callPrompt!.selected.name}, or "No" to cancel.';
        return;
      }
    } finally {
      audio16k.fillRange(0, audio16k.length, 0);
      if (!_awaitingCallReply) {
        _processingTurn = false;
        audioEnergy.value = 0.0;
        if (isArmed.value) {
          await Future<void>.delayed(const Duration(milliseconds: 1200));
          if (isArmed.value && !_processingTurn) {
            holoState.value = AssistantHoloState.listening;
            statusText.value = 'Armed · mic live · say "Hey NORYX"';
          }
        }
      }
    }
  }

  Future<void> _processCallConfirmationAudio(Float32List audio16k) async {
    try {
      final pending = pendingCall.value;
      if (pending == null) return;
      final enrolled = await _ownerVoice.hasEnrolledProfile();
      if (requireOwnerVoice && enrolled) {
        final check = await _ownerVoice.verifyAudio(audio16k);
        if (!check.accepted) {
          pendingCall.value = null;
          await _router.cancelCall(pending.request, principal: ActionPrincipal.interactiveUi);
          const msg = 'Owner voice not recognized. Call cancelled.';
          statusText.value = msg;
          lastReply.value = msg;
          holoState.value = AssistantHoloState.error;
          await _speakGuarded(msg);
          return;
        }
      }
      final asrFiles = await _findAsrModel();
      if (asrFiles == null) {
        await resolvePendingCall(confirmed: false);
        return;
      }
      final trimmed = _trimCommandAudio(audio16k);
      final answer = await _whisper.transcribe(
        encoder: asrFiles.encoder,
        decoder: asrFiles.decoder,
        tokens: asrFiles.tokens,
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
          statusText.value = 'Armed · mic live · say "Hey NORYX"';
        }
      }
    }
  }

  Future<({String transcript, String reply, PendingVoiceCall? callPrompt})>
      _evaluateCommandAudio(Float32List audio16k, {required bool speakReply}) async {
    // 1. Owner voice check (personalization gate when enrolled)
    final enrolled = await _ownerVoice.hasEnrolledProfile();
    if (requireOwnerVoice && enrolled) {
      holoState.value = AssistantHoloState.verifyingOwner;
      statusText.value = 'Verifying your voice…';
      final check = await _ownerVoice.verifyAudio(audio16k);
      if (!check.accepted) {
        holoState.value = AssistantHoloState.error;
        final msg = check.score <= 0
            ? check.reason
            : 'I didn’t recognize your voice (${check.score.toStringAsFixed(2)}).';
        statusText.value = msg;
        lastReply.value = msg;
        if (speakReply) await _speakGuarded(msg);
        return (transcript: '', reply: msg, callPrompt: null);
      }
    }

    // 2. Offline Whisper ASR (English / Hindi / Marathi / Hinglish)
    holoState.value = AssistantHoloState.recognisingSpeech;
    statusText.value = 'Transcribing offline…';
    final asrFiles = await _findAsrModel();
    if (asrFiles == null) {
      holoState.value = AssistantHoloState.error;
      const msg = 'Download Whisper Tiny (ASR) in Model Manager to understand voice commands.';
      statusText.value = msg;
      lastReply.value = msg;
      if (speakReply) await _speakGuarded(msg);
      return (transcript: '', reply: msg, callPrompt: null);
    }

    final trimmed = _trimCommandAudio(audio16k);
    if (trimmed.length < _sampleRate ~/ 4) {
      holoState.value = AssistantHoloState.error;
      const msg = 'I didn’t hear anything. Try speaking a bit louder.';
      statusText.value = msg;
      lastReply.value = msg;
      if (speakReply) await _speakGuarded(msg);
      return (transcript: '', reply: msg, callPrompt: null);
    }

    final rawTranscript = await _whisper.transcribe(
      encoder: asrFiles.encoder,
      decoder: asrFiles.decoder,
      tokens: asrFiles.tokens,
      samples: trimmed,
    );
    final transcript = ActionRouter.normalizeSpokenCommand(rawTranscript);
    lastTranscript.value = rawTranscript.trim();
    if (transcript.isEmpty) {
      holoState.value = AssistantHoloState.error;
      const msg = 'Sorry, I didn’t catch that.';
      statusText.value = msg;
      lastReply.value = msg;
      if (speakReply) await _speakGuarded(msg);
      return (transcript: '', reply: msg, callPrompt: null);
    }

    // 3. Execute smart normalized local action or local Qwen2.5 LLM
    holoState.value = AssistantHoloState.executing;
    statusText.value = 'Processing: "$transcript"';
    final routed = await _router.execute(
      transcript,
      principal: ActionPrincipal.interactiveUi,
    );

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
      if (speakReply) await _speakGuarded(routed.message);
      return (transcript: rawTranscript.trim(), reply: routed.message, callPrompt: prompt);
    }

    String reply;
    if (routed.handled) {
      reply = routed.message;
    } else {
      final selectedLlm = await LocalRuntimePreferences.instance.readSelectedModelPath();
      if (selectedLlm == null) {
        reply = 'No local LLM connected. Open Model Manager to download Qwen2.5 0.5B.';
      } else {
        holoState.value = AssistantHoloState.interpretingCommand;
        statusText.value = 'Thinking locally…';
        if (LocalLlmService.instance.activePath != selectedLlm) {
          await LocalLlmService.instance.load(selectedLlm);
        }
        reply = await LocalLlmService.instance.generate(
          transcript,
          maxTokensOverride: 96,
          conciseVoiceMode: true,
        );
      }
    }

    lastReply.value = reply;
    holoState.value = AssistantHoloState.speaking;
    statusText.value = reply;
    if (speakReply) await _speakGuarded(reply);
    return (transcript: rawTranscript.trim(), reply: reply, callPrompt: null);
  }

  /// Gentle silence trim keeping a 160 ms head/tail pad so short words like
  /// "call mummy" or "yes" are never clipped before Whisper decoding.
  static Float32List _trimCommandAudio(Float32List audio) {
    final core = OwnerVoiceService.energyTrim(audio, frame: 320, rmsFloor: 0.008);
    if (core.isEmpty) return audio;
    const pad = 2560; // 160 ms at 16 kHz
    final out = Float32List(core.length + pad * 2);
    out.setRange(pad, pad + core.length, core);
    return out;
  }

  Future<({String encoder, String decoder, String tokens})?> _findAsrModel() async {
    final support = await getApplicationSupportDirectory();
    final asrRoot = Directory(p.join(support.path, 'models', 'asr'));
    if (!await asrRoot.exists()) return null;
    final selectedId = await LocalRuntimePreferences.instance.readSelectedRoleModel(ModelRole.asr);
    final dirs = asrRoot.listSync(followLinks: false).whereType<Directory>().toList();
    if (selectedId != null) {
      dirs.sort((a, b) => p.basename(a.path) == selectedId ? -1 : p.basename(b.path) == selectedId ? 1 : 0);
    }
    for (final dir in dirs) {
      final files = dir.listSync(followLinks: false).whereType<File>().toList();
      final enc = files.where((f) => p.basename(f.path).endsWith('-encoder.int8.onnx')).firstOrNull;
      final dec = files.where((f) => p.basename(f.path).endsWith('-decoder.int8.onnx')).firstOrNull;
      final tok = files.where((f) => p.basename(f.path).endsWith('-tokens.txt')).firstOrNull;
      if (enc != null && dec != null && tok != null) {
        return (encoder: enc.path, decoder: dec.path, tokens: tok.path);
      }
    }
    return null;
  }

  Future<void> dismissOverlay() async {
    overlayOpen.value = false;
    try { await _bridge.dismissWakeOverlay(); } catch (_) {}
  }

  Future<void> stop() async {
    isArmed.value = false;
    _capturingCommand = false;
    _capturingEnrollmentSample = false;
    _activeSampleCallback = null;
    _awaitingCallReply = false;
    _processingTurn = false;
    _armedFrameCount = 0;
    pendingCall.value = null;
    _cmdBuffer.clear();
    audioEnergy.value = 0.0;
    holoState.value = AssistantHoloState.idle;
    statusText.value = 'Stopped · microphone off';

    final captureId = _activeCaptureId;
    _activeCaptureId = null;
    if (captureId != null) {
      try { await _bridge.stopVoiceCapture(captureId: captureId); } catch (_) {}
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
  }
}
