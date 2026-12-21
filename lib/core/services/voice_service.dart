import 'dart:async';

import 'sherpa_speech_engine.dart';
import 'voice_auth_service.dart';
import '../models/wake_word_detection.dart';

/// Coordinates the explicitly armed wake-word stage.
///
/// A wake-word hit is not authentication. Until owner enrollment/verification
/// is operational, the service immediately stops capture and accepts no command.
class VoiceService {
  VoiceService({SherpaSpeechEngine? engine, VoiceAuthService? authentication})
      : _engine = engine ?? SherpaSpeechEngine(),
        _authentication = authentication ?? VoiceAuthService() {
    _wakeSubscription = _engine.wakeEvents.listen(
      (_) {
        _armed = false;
        unawaited(_engine.stop());
      },
      onError: (Object _, StackTrace __) {
        _armed = false;
        unawaited(_engine.stop());
      },
    );
  }

  final SherpaSpeechEngine _engine;
  final VoiceAuthService _authentication;
  late final StreamSubscription<WakeWordDetection> _wakeSubscription;
  bool _armed = false;
  bool _disposed = false;
  Future<void>? _stopOperation;

  bool get isArmed => _armed;
  Stream<WakeWordDetection> get wakeEvents => _engine.wakeEvents;
  Future<bool> get isOwnerVerificationOperational => _authentication.isOperational;

  Future<bool> canArmWakeWord() => _engine.canArmWakeWord();

  Future<void> arm() async {
    if (_disposed) throw StateError('Voice service has been disposed.');
    if (_armed) return;
    final stopping = _stopOperation;
    if (stopping != null) await stopping;
    await _engine.startArmed();
    _armed = _engine.isArmed;
  }

  Future<void> stop() {
    _armed = false;
    final active = _stopOperation;
    if (active != null) return active;
    final operation = _engine.stop();
    _stopOperation = operation;
    return operation.whenComplete(() => _stopOperation = null);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _armed = false;
    // Engine disposal owns the stop barrier. Mark this service terminal only
    // after that barrier succeeds so an unconfirmed native shutdown is retryable.
    await _wakeSubscription.cancel();
    await _engine.dispose();
    _disposed = true;
  }
}
