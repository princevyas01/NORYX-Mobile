import 'dart:async';
import 'package:flutter/services.dart';

/// Thin Flutter bridge to the native Android foreground microphone service.
/// The UI must request RECORD_AUDIO before calling start().
class NoryxVoiceBridge {
  static const MethodChannel _methods =
      MethodChannel('com.noryx.mobile/voice');
  static const EventChannel _events =
      EventChannel('com.noryx.mobile/voice_events');

  Stream<String> get statusEvents =>
      _events.receiveBroadcastStream().where((value) => value is String).cast<String>();

  Future<void> start() async {
    await _methods.invokeMethod<bool>('start');
  }

  Future<void> stop() async {
    await _methods.invokeMethod<bool>('stop');
  }

  Future<String> status() async {
    return (await _methods.invokeMethod<String>('status')) ?? 'unknown';
  }
}
