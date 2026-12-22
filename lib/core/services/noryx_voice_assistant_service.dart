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
import 'owner_voice_service.dart';
import 'pcm16_decoder.dart';
import 'sherpa_kws_worker.dart';

/// End-to-end user-armed local voice assistant loop:
///   STOPPED -> ARMED (tiny KWS only, Hey NORYX) ->
///   WAKE_DETECTED (lock-screen golden particle entity!) ->
///   CAPTURING_COMMAND (up to 6s, auto-stops on silence) ->
///   VERIFYING_OWNER (real WeSpeaker/3D-Speaker ONNX cosine match if enrolled) ->
///   RECOGNISING_SPEECH (real Whisper Tiny/Base int8 offline ASR) ->
///   EXECUTING (safe deterministic actions or local Qwen2.5 LLM; calls stay confirmed!) ->
///   SPEAKING (real Piper/Kokoro offline TTS via Android AudioTrack) ->
///   ARMED (releases ASR/TTS/LLM immediately!).
class NoryxVoiceAssistantService {
  NoryxVoiceAssistantService._();
  static final instance = NoryxVoiceAssistantService._();

  final AndroidBridge _bridge = AndroidBridge();
  final OwnerVoiceService _ownerVoice = OwnerVoiceService.instance;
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

  /// When true, unverified speakers are rejected whenever an owner profile is enrolled.
  bool requireOwnerVoice = true;

  SherpaKwsWorker? _kwsWorker;
  KwsModelPackLease? _kwsLease;
  StreamSubscription<Object?>? _audioSub;
  StreamSubscription<String>? _kwsSub;
  String? _activeCaptureId;

  bool _capturingCommand = false;
  bool _capturingEnrollmentSample = false;
  final List<double> _cmdBuffer = [];
  DateTime? _cmdStartedAt;
  DateTime? _lastSpeechAt;
  bool _heardSpeechInCmd = false;
  bool _processingTurn = false;

  static const int _sampleRate = 16000;
  static const int _maxCmdSamples = _sampleRate * 6;
  static const double _speechRmsThreshold = 0.015;

  /// Arms continuous user-visible foreground listening for "Hey NORYX".
  /// Requires Microphone + Notification permissions to already be granted.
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

  /// Records a single ~3.5s voice sample in-memory for owner enrollment or testing.
  Future<Float32List> captureSingleUtterance({Duration duration = const Duration(seconds: 4)}) async {
    final alreadyArmed = isArmed.value;
    StreamSubscription<Object?>? tempSub;
    String? tempCaptureId;
    final completer = Completer<Float32List>();
    _cmdBuffer.clear();
    _capturingEnrollmentSample = true;

    final timer = Timer(duration, () {
      if (!completer.isCompleted) {
        _capturingEnrollmentSample = false;
        completer.complete(Float32List.fromList(_cmdBuffer));
        _cmdBuffer.clear();
      }
    });

    try {
      if (!alreadyArmed) {
        tempCaptureId = 'enroll-${DateTime.now().microsecondsSinceEpoch}';
        tempSub = _bridge.voiceCaptureEvents.listen((event) {
          if (event is! Map || event['type'] != 'audio') return;
          final frame = VoiceAudioFrame.fromEvent(event);
          final samples = decodePcm16Le(frame.pcm16);
          _updateAudioEnergy(samples);
          if (_capturingEnrollmentSample) _cmdBuffer.addAll(samples);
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

  /// Manually opens the golden particle entity & starts one voice command turn (push-to-talk).
  Future<void> triggerManualWakeTurn() async {
    if (!isArmed.value) {
      await armWakeAssistant();
    }
    await _onWakeDetected('PUSH_TO_TALK');
  }

  void _onAudioEvent(Object? event, SherpaKwsWorker worker, String captureId) {
    if (event is! Map) return;
    if (event['captureId'] != null && event['captureId'] != captureId) return;
    final type = event['type'];
    if (type == 'status' && event['status'] == 'stopped' && isArmed.value) {
      // User tapped Stop on notification or system killed recorder.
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

    if (_capturingCommand) {
      _cmdBuffer.addAll(samples);
      final now = DateTime.now();
      if (rms >= _speechRmsThreshold) {
        _heardSpeechInCmd = true;
        _lastSpeechAt = now;
      }
      final elapsed = _cmdStartedAt == null ? Duration.zero : now.difference(_cmdStartedAt!);
      final silenceFor = _lastSpeechAt == null ? Duration.zero : now.difference(_lastSpeechAt!);
      if (_cmdBuffer.length >= _maxCmdSamples ||
          elapsed.inMilliseconds >= 6000 ||
          (_heardSpeechInCmd && elapsed.inMilliseconds >= 1200 && silenceFor.inMilliseconds >= 1100)) {
        _capturingCommand = false;
        final audio = Float32List.fromList(_cmdBuffer);
        _cmdBuffer.clear();
        unawaited(_processCommandAudio(audio));
      }
      return;
    }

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
    if (_processingTurn || _capturingCommand) return;
    _processingTurn = true;
    lastTranscript.value = '';
    lastReply.value = '';
    holoState.value = AssistantHoloState.wakeDetected;
    statusText.value = 'Detected ($keyword) — listening for command…';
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

  Future<void> _processCommandAudio(Float32List audio16k) async {
    try {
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
          await _speakIfTtsInstalled('Owner voice not recognized.');
          return;
        }
      }

      // 2. Offline Whisper ASR (English / Hindi / Marathi / Hinglish)
      holoState.value = AssistantHoloState.recognisingSpeech;
      statusText.value = 'Transcribing offline…';
      final asrFiles = await _findAsrModel();
      if (asrFiles == null) {
        holoState.value = AssistantHoloState.error;
        final msg = 'Download Whisper Tiny (ASR) in Model Manager to understand voice commands.';
        statusText.value = msg;
        lastReply.value = msg;
        return;
      }

      final transcript = await _transcribeWhisper(
        encoder: asrFiles.encoder,
        decoder: asrFiles.decoder,
        tokens: asrFiles.tokens,
        samples: audio16k,
      );
      lastTranscript.value = transcript;
      if (transcript.trim().isEmpty) {
        holoState.value = AssistantHoloState.error;
        statusText.value = 'No speech detected.';
        lastReply.value = 'I did not catch that.';
        return;
      }

      // 3. Execute safe deterministic local action or local Qwen2.5 LLM
      holoState.value = AssistantHoloState.executing;
      statusText.value = 'Processing: "$transcript"';
      final routed = await _router.execute(
        transcript,
        principal: ActionPrincipal.interactiveUi,
      );

      String reply;
      if (routed.requiresCallConfirmation) {
        reply = 'Please unlock and confirm the call manually in NORYX. Automatic calling is blocked for your safety.';
      } else if (routed.handled) {
        reply = routed.message;
      } else {
        final selectedLlm = await LocalRuntimePreferences.instance.readSelectedModelPath();
        if (selectedLlm == null) {
          reply = 'No local LLM connected. Open Model Manager to download Qwen2.5 0.5B.';
        } else {
          holoState.value = AssistantHoloState.interpretingCommand;
          statusText.value = 'Thinking locally (no cloud)…';
          if (LocalLlmService.instance.activePath != selectedLlm) {
            await LocalLlmService.instance.load(selectedLlm);
          }
          reply = await LocalLlmService.instance.generate(transcript);
        }
      }

      lastReply.value = reply;
      holoState.value = AssistantHoloState.speaking;
      statusText.value = reply;
      await _speakIfTtsInstalled(reply);
    } catch (error) {
      holoState.value = AssistantHoloState.error;
      statusText.value = 'Voice turn error: $error';
      lastReply.value = 'Error: $error';
    } finally {
      audio16k.fillRange(0, audio16k.length, 0);
      _processingTurn = false;
      audioEnergy.value = 0.0;
      if (isArmed.value) {
        await Future<void>.delayed(const Duration(seconds: 2));
        if (isArmed.value && !_processingTurn) {
          holoState.value = AssistantHoloState.listening;
          statusText.value = 'Armed · say "Hey NORYX"';
        }
      }
    }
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

  Future<void> _speakIfTtsInstalled(String text) async {
    final clean = text.trim();
    if (clean.isEmpty) return;
    final ttsCfg = await _findTtsModel();
    if (ttsCfg == null) return;
    try {
      final shortText = clean.length > 280 ? '${clean.substring(0, 277)}…' : clean;
      final audio = await Isolate.run<({List<double> samples, int sampleRate})>(() async {
        await sherpa.initBindingsAsync();
        final tts = sherpa.OfflineTts(
          sherpa.OfflineTtsConfig(
            model: sherpa.OfflineTtsModelConfig(
              vits: sherpa.OfflineTtsVitsModelConfig(
                model: ttsCfg.model,
                tokens: ttsCfg.tokens,
                dataDir: ttsCfg.dataDir,
              ),
              numThreads: 2,
              provider: 'cpu',
            ),
          ),
        );
        try {
          final generated = tts.generate(text: shortText, sid: 0, speed: 1.0);
          return (
            samples: generated.samples.map((e) => e.toDouble()).toList(growable: false),
            sampleRate: generated.sampleRate,
          );
        } finally {
          tts.free();
        }
      });
      if (audio.samples.isNotEmpty) {
        await _bridge.playPcm(samples: audio.samples, sampleRate: audio.sampleRate);
      }
    } catch (_) {}
  }

  Future<({String model, String tokens, String dataDir})?> _findTtsModel() async {
    final support = await getApplicationSupportDirectory();
    final ttsRoot = Directory(p.join(support.path, 'models', 'tts'));
    if (!await ttsRoot.exists()) return null;
    final selectedId = await LocalRuntimePreferences.instance.readSelectedRoleModel(ModelRole.tts);
    final dirs = ttsRoot.listSync(followLinks: false).whereType<Directory>().toList();
    if (selectedId != null) {
      dirs.sort((a, b) => p.basename(a.path) == selectedId ? -1 : p.basename(b.path) == selectedId ? 1 : 0);
    }
    for (final dir in dirs) {
      final files = dir.listSync(followLinks: false).whereType<File>().toList();
      final model = files.where((f) => p.basename(f.path).endsWith('.onnx')).firstOrNull;
      final tok = files.where((f) => p.basename(f.path) == 'tokens.txt').firstOrNull;
      final espeak = Directory(p.join(dir.path, 'espeak-ng-data'));
      if (model != null && tok != null && await espeak.exists()) {
        return (model: model.path, tokens: tok.path, dataDir: espeak.path);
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
    _processingTurn = false;
    _cmdBuffer.clear();
    audioEnergy.value = 0.0;
    holoState.value = AssistantHoloState.idle;
    statusText.value = 'Stopped · microphone off';

    final captureId = _activeCaptureId;
    _activeCaptureId = null;
    if (captureId != null) {
      try { await _bridge.stopVoiceCapture(captureId: captureId); } catch (_) {}
    }
    try { await _bridge.stopPcm(); } catch (_) {}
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
