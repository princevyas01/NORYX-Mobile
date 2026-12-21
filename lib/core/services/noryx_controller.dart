import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/noryx_state.dart';
import 'action_router.dart';
import 'action_security_service.dart';
import 'runtime_journal.dart';
import 'voice_service.dart';
import '../models/wake_word_detection.dart';

class NoryxController extends ChangeNotifier {
  NoryxController({ActionRouter? router, VoiceService? voice})
      : _router = router ?? ActionRouter(),
        _voice = voice ?? VoiceService() {
    _wakeSubscription = _voice.wakeEvents.listen(
      _onWakeWord,
      onError: _onVoiceError,
    );
  }

  final ActionRouter _router;
  final VoiceService _voice;
  late final StreamSubscription<WakeWordDetection> _wakeSubscription;
  bool _disposed = false;
  AssistantMode mode = AssistantMode.stopped;
  String currentTask = 'Idle';
  String lastResult = 'Ready for deterministic local commands.';

  Future<ActionResult> execute(String command) async {
    // This controller represents the voice-originated path, not typed chat.
    // No caller may route a wake event as an action without an authenticated
    // owner session and a future session-bound action grant.
    if (!await _voice.isOwnerVerificationOperational) {
      const denied = ActionResult(message: 'Voice action denied. Owner verification and the authenticated command session are not operational. No action was routed.');
      lastResult = denied.message;
      currentTask = 'Idle';
      mode = AssistantMode.stopped;
      notifyListeners();
      return denied;
    }
    mode = AssistantMode.processing;
    currentTask = command;
    notifyListeners();
    try {
      final result = await _router.execute(command, principal: ActionPrincipal.verifiedVoiceSession);
      lastResult = result.message;
      await RuntimeJournal.instance.record('command_routed', {'characters': command.length, 'requiresConfirmation': result.requiresCallConfirmation});
      return result;
    } catch (error) {
      lastResult = 'The requested action failed: $error';
      await RuntimeJournal.instance.record('command_failed', {'errorType': error.runtimeType.toString()});
      return ActionResult(message: lastResult);
    } finally {
      mode = _voice.isArmed ? AssistantMode.armed : AssistantMode.stopped;
      currentTask = 'Idle';
      notifyListeners();
    }
  }

  void _onWakeWord(WakeWordDetection detection) {
    mode = AssistantMode.stopped;
    currentTask = 'Idle';
    lastResult = 'Wake phrase detected (${detection.keyword}). Owner voice verification is not operational yet. No command was captured or executed.';
    unawaited(RuntimeJournal.instance.record('wake_phrase_detected', {
      'timestamp': detection.detectedAt.toUtc().toIso8601String(),
      'commandAccepted': false,
    }));
    notifyListeners();
  }

  void _onVoiceError(Object error, StackTrace stack) {
    mode = AssistantMode.stopped;
    currentTask = 'Idle';
    lastResult = 'Local microphone or wake-word processing stopped safely: ${error.runtimeType}.';
    notifyListeners();
  }

  @override
  void dispose() {
    if (!_disposed) {
      _disposed = true;
      unawaited(_wakeSubscription.cancel());
      unawaited(_voice.dispose());
    }
    super.dispose();
  }

  Future<void> armVoice() async {
    if (_disposed) throw StateError('NORYX controller has been disposed.');
    // The only currently available microphone path is the explicitly labelled
    // KWS diagnostic in Security Centre. Production voice sessions stay locked
    // until speaker verification and the complete post-wake pipeline are tested.
    if (!await _voice.isOwnerVerificationOperational) {
      throw StateError(
        'Production voice commands are disabled. Owner voice verification is not operational. '
        'Use the isolated wake-word diagnostic in Security Centre instead.',
      );
    }
    await _voice.arm();
    mode = AssistantMode.armed;
    notifyListeners();
  }

  Future<void> stopVoice() async {
    if (_disposed) return;
    await _voice.stop();
    mode = AssistantMode.stopped;
    notifyListeners();
  }
}
