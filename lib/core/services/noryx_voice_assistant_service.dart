import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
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

/// End-to-end user-armed local voice assistant loop:
///   STOPPED -> ARMED (tiny KWS only, Hey NORYX) ->
///   WAKE_DETECTED (lock-screen golden particle entity!) ->
///   CAPTURING_COMMAND (up to 6s, auto-stops on silence) ->
///   VERIFYING_OWNER (real WeSpeaker/3D-Speaker ONNX cosine match if enrolled) ->
///   RECOGNISING_SPEECH (real Whisper Tiny/Base int8 offline ASR) ->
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
  bool _awaitingCallReply = false;
  DateTime? _suppressKwsUntil;
  final List<double> _cmdBuffer = [];
  DateTime? _cmdStartedAt;
  DateTime? _lastSpeechAt;
  bool _heardSpeechInCmd = false;
  bool _processingTurn = false;

  static const int _sampleRate = 16000;
  static const int _maxCmdSamples = _sampleRate * 6;
  static const double _speechRmsThreshold = 0.012;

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
    final worker = SherpaKwsWorker(maxOutstandingFrames: 6, stopOnWake: false);
    _kwsWorker = worker;
    await worker.start(pack);

    final captureId = 'wake-${DateTime.now().microsecondsSinceEpoch}';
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

    await _bridge.startVoiceCapture(captureId: captureId);
    isArmed.value = true;
    holoState.value = AssistantHoloState.listening;
    statusText.value = 'Armed · say "Hey NORYX" (runs even when locked)';
  }

  /// Records a single voice sample in-memory (works even when KWS is NOT downloaded!).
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

    void finish() {
      if (!completer.isCompleted) {
        _capturingEnrollmentSample = false;
        completer.complete(Float32List.fromList(_cmdBuffer));
        _cmdBuffer.clear();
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

    try {
      if (!alreadyArmed) {
        tempCaptureId = 'ptt-${DateTime.now().microsecondsSinceEpoch}';
        tempSub = _bridge.voiceCaptureEvents.listen((event) {
          if (event is! Map || event['type'] != 'audio') return;
          final frame = VoiceAudioFrame.fromEvent(event);
          consumeSamples(decodePcm16Le(frame.pcm16));
        });
        await _bridge.startVoiceCapture(captureId: tempCaptureId);
      }
      return await completer.future;
    } finally {
      timer.cancel();
      _capturingEnrollmentSample = false;
      audioEnergy.value = 0.0;
      if (tempCaptureId != null) {
        try { await _bridge.stopVoiceCapture(captureId: tempCaptureId); } catch (_) {}
      }
      await tempSub?.cancel();
    }
  }

  /// Manually opens the golden particle entity & runs ONE voice turn
  /// (works both when armed AND without requiring the KWS model pack!).
  Future<void> triggerManualWakeTurn() async {
    if (_processingTurn || _capturingCommand) return;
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
    if (type == 'status' && event['status'] == 'stopped' && isArmed.value) {
      unawaited(stop());
      return;
    }
    if (type != 'audio') return;
    final frame = VoiceAudioFrame.fromEvent(event);
    final samples = decodePcm16Le(frame.pcm16);
    final rms = _updateAudioEnergy(samples);

    if (_capturingEnrollmentSample) {
      _cmdBuffer.addAll(samples);
      return;
    }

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

    if (!_processingTurn && worker.isRunning && worker.pendingFrames < 4) {
      try {
        worker.addPcm(samples);
      } catch (_) {}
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
        // Automatically listen for verbal "Yes" / "No" confirmation!
        _awaitingCallReply = true;
        _cmdBuffer.clear();
        _heardSpeechInCmd = false;
        _cmdStartedAt = DateTime.now();
        _lastSpeechAt = DateTime.now();
        _capturingCommand = true;
        holoState.value = AssistantHoloState.capturingCommand;
        statusText.value = 'Say "Yes" to call ${outcome.callPrompt!.selected.name}, or "No" to cancel.';
        return; // keep _processingTurn = true during confirmation window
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
            statusText.value = 'Armed · say "Hey NORYX"';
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
          final msg = 'Owner voice not recognized. Call cancelled.';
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
      final answer = await _transcribeWhisper(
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
          statusText.value = 'Armed · say "Hey NORYX"';
        }
      }
    }
  }

  Future<({String transcript, String reply, PendingVoiceCall? callPrompt})>
      _evaluateCommandAudio(Float32List audio16k, {required bool speakReply}) async {
    // 1. Owner voice check (personalization / low-trust gate when enrolled)
    final enrolled = await _ownerVoice.hasEnrolledProfile();
    if (requireOwnerVoice && enrolled) {
      holoState.value = AssistantHoloState.verifyingOwner;
      statusText.value = 'Verifying owner voice…';
      final check = await _ownerVoice.verifyAudio(audio16k);
      if (!check.accepted) {
        holoState.value = AssistantHoloState.error;
        final msg = 'Owner voice not recognized (${check.score.toStringAsFixed(2)}).';
        statusText.value = msg;
        lastReply.value = msg;
        if (speakReply) await _speakGuarded('Owner voice not recognized.');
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
      const msg = 'I did not hear any speech. Try speaking a bit louder.';
      statusText.value = msg;
      lastReply.value = msg;
      if (speakReply) await _speakGuarded(msg);
      return (transcript: '', reply: msg, callPrompt: null);
    }

    final rawTranscript = await _transcribeWhisper(
      encoder: asrFiles.encoder,
      decoder: asrFiles.decoder,
      tokens: asrFiles.tokens,
      samples: trimmed,
    );
    final transcript = ActionRouter.normalizeSpokenCommand(rawTranscript);
    lastTranscript.value = rawTranscript.trim();
    if (transcript.isEmpty) {
      holoState.value = AssistantHoloState.error;
      const msg = 'I did not catch that.';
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
        reply = await LocalLlmService.instance.generate(transcript);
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

  Future<String> _transcribeWhisper({
    required String encoder,
    required String decoder,
    required String tokens,
    required Float32List samples,
  }) =>
      Isolate.run<String>(() async {
        await sherpa.initBindingsAsync();
        final recognizer = sherpa.OfflineRecognizer(
          sherpa.OfflineRecognizerConfig(
            model: sherpa.OfflineModelConfig(
              whisper: sherpa.OfflineWhisperModelConfig(
                encoder: encoder,
                decoder: decoder,
                language: '',
                task: 'transcribe',
              ),
              tokens: tokens,
              modelType: 'whisper',
              numThreads: 2,
              provider: 'cpu',
            ),
          ),
        );
        final stream = recognizer.createStream();
        try {
          stream.acceptWaveform(samples: samples, sampleRate: _sampleRate);
          recognizer.decode(stream);
          return recognizer.getResult(stream).text.trim();
        } finally {
          stream.free();
          recognizer.free();
        }
      });

  Future<void> dismissOverlay() async {
    overlayOpen.value = false;
    try { await _bridge.dismissWakeOverlay(); } catch (_) {}
  }

  Future<void> stop() async {
    isArmed.value = false;
    _capturingCommand = false;
    _awaitingCallReply = false;
    _processingTurn = false;
    pendingCall.value = null;
    _cmdBuffer.clear();
    audioEnergy.value = 0.0;
    holoState.value = AssistantHoloState.idle;
    statusText.value = 'Stopped · microphone off';

    final captureId = _activeCaptureId;
    _activeCaptureId = null;
    if (captureId != null) {
      try { await _bridge.stopVoiceCapture(captureId: captureId); } catch (_) {}
    }
    await _tts.stop();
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
