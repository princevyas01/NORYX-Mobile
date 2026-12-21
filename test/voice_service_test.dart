import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/models/wake_word_detection.dart';
import 'package:noryx_mobile/core/services/sherpa_speech_engine.dart';
import 'package:noryx_mobile/core/services/voice_auth_service.dart';
import 'package:noryx_mobile/core/services/noryx_controller.dart';
import 'package:noryx_mobile/core/services/voice_service.dart';

class _FakeEngine extends SherpaSpeechEngine {
  final StreamController<WakeWordDetection> controller = StreamController.broadcast();
  bool active = false;
  bool disposed = false;
  int stopFailuresRemaining = 0;

  @override
  bool get isArmed => active;

  @override
  Stream<WakeWordDetection> get wakeEvents => controller.stream;

  @override
  Future<bool> canArmWakeWord() async => true;

  @override
  Future<void> startArmed() async {
    if (disposed) throw StateError('disposed');
    active = true;
  }

  @override
  Future<void> stop() async {
    if (stopFailuresRemaining > 0) {
      stopFailuresRemaining--;
      throw StateError('native stop was not confirmed');
    }
    active = false;
  }

  @override
  Future<void> dispose() async {
    await stop();
    active = false;
    disposed = true;
    await controller.close();
  }
}

class _UnavailableAuth extends VoiceAuthService {
  @override
  Future<bool> get isOperational async => false;
}

void main() {
  group('VoiceService wake-word security boundary', () {
    late _FakeEngine engine;
    late VoiceService service;

    setUp(() {
      engine = _FakeEngine();
      service = VoiceService(engine: engine, authentication: _UnavailableAuth());
    });

    tearDown(() async {
      await service.dispose();
    });

    test('allows a local KWS-only diagnostic arm without owner verification', () async {
      expect(await service.isOwnerVerificationOperational, isFalse);
      expect(await service.canArmWakeWord(), isTrue);
      await service.arm();
      expect(service.isArmed, isTrue);
      expect(engine.active, isTrue);
    });

    test('a wake hit stops microphone/KWS when owner verification is unavailable', () async {
      await service.arm();
      engine.controller.add(WakeWordDetection(keyword: 'NORYX', detectedAt: DateTime.utc(2026, 1, 1)));
      await Future<void>.delayed(Duration.zero);
      expect(engine.active, isFalse);
      expect(service.isArmed, isFalse);
    });

    test('production controller refuses arm until owner verification is operational', () async {
      final controller = NoryxController(voice: service);
      await expectLater(controller.armVoice(), throwsStateError);
      expect(engine.active, isFalse);
      expect(controller.mode.name, 'stopped');
      controller.dispose();
    });

    test('stop is safe when already stopped', () async {
      await service.stop();
      await service.stop();
      expect(engine.active, isFalse);
    });

    test('failed native stop keeps service disposal retryable', () async {
      engine.stopFailuresRemaining = 1;
      await expectLater(service.dispose(), throwsStateError);
      expect(engine.disposed, isFalse);

      await service.dispose();
      expect(engine.disposed, isTrue);
    });

    test('dispose releases the engine and rejects a later arm', () async {
      await service.dispose();
      expect(engine.disposed, isTrue);
      await expectLater(service.arm(), throwsStateError);
    });
  });
}
