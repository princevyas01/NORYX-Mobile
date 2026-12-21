import 'package:flutter/services.dart';

import '../models/voice_audio_frame.dart';

import '../models/noryx_state.dart';

class AndroidBridge {
  static const _channel = MethodChannel('com.noryx.mobile/native');
  static const _voiceAudioChannel = EventChannel('com.noryx.mobile/voice_audio');

  Stream<Object?> get voiceCaptureEvents => _voiceAudioChannel.receiveBroadcastStream();
  Stream<VoiceAudioFrame> get voiceAudioFrames => voiceCaptureEvents
      .where((event) => event is Map && event['type'] == 'audio')
      .map(VoiceAudioFrame.fromEvent);

  Future<void> startVoiceCapture({required String captureId}) =>
      _channel.invokeMethod<void>('startVoiceCapture', {'captureId': captureId});
  Future<bool> stopVoiceCapture({required String captureId}) async =>
      await _channel.invokeMethod<bool>('stopVoiceCapture', {'captureId': captureId}) ?? false;

  Future<DeviceSnapshot> getDeviceInfo() async {
    final value = await _channel.invokeMapMethod<String, dynamic>('getDeviceInfo');
    if (value == null) throw PlatformException(code: 'DEVICE_INFO_EMPTY', message: 'Android returned no device information.');
    return DeviceSnapshot.fromMap(value);
  }

  Future<void> launchApp(String packageName) => _channel.invokeMethod<void>('launchApp', {'packageName': packageName});

  Future<List<ContactMatch>> resolveContacts(String query) async {
    final rows = await _channel.invokeListMethod<dynamic>('resolveContacts', {'query': query});
    return (rows ?? const []).map((row) => ContactMatch.fromMap(Map<dynamic, dynamic>.from(row as Map))).toList();
  }

  Future<void> openDialer(String number) => _channel.invokeMethod<void>('openDialer', {'number': number});
  Future<void> openSettings(String section) => _channel.invokeMethod<void>('openSettings', {'section': section});
  Future<void> openAccessibilitySettings() => _channel.invokeMethod<void>('openAccessibilitySettings');
  Future<String> readScreenText() async => await _channel.invokeMethod<String>('readScreenText') ?? '';
  Future<bool> performAccessibilityAction(String action, {String? targetText}) async =>
      await _channel.invokeMethod<bool>('performAccessibilityAction', {'action': action, 'targetText': targetText}) ?? false;

  Future<void> scheduleReminder({required String id, required String title, required String body, required DateTime fireAt}) =>
      _channel.invokeMethod<void>('scheduleReminder', {
        'id': id,
        'title': title,
        'body': body,
        'fireAt': fireAt.millisecondsSinceEpoch,
      });

  Future<void> cancelReminder(String id) => _channel.invokeMethod<void>('cancelReminder', {'id': id});

  Future<void> reschedulePendingReminders() =>
      _channel.invokeMethod<void>('reschedulePendingReminders');

  Future<Map<String, String>> getReminderTerminalStates() async {
    final values = await _channel.invokeMapMethod<String, dynamic>(
      'getReminderTerminalStates',
    );
    return (values ?? const {}).map(
      (key, value) => MapEntry(key, value.toString()),
    );
  }

  Future<void> acknowledgeReminderTerminalStates(List<String> ids) =>
      _channel.invokeMethod<void>(
        'acknowledgeReminderTerminalStates',
        {'ids': ids},
      );
}
