import 'package:flutter/services.dart';

import '../models/voice_audio_frame.dart';

import '../models/noryx_state.dart';

/// Read-only native microphone & wake diagnostic counters returned by
/// `MainActivity`'s `"getVoiceDiagCounters"` MethodChannel handler.
typedef VoiceDiagCounters = ({
  int framesRead,
  double rms,
  double peak,
  int zeroFrames,
  String audioSource,
  bool? isClientSilenced,
  int overflowCount,
  int droppedNoSink,
  bool activityResumed,
});

class AndroidBridge {
  static const _channel = MethodChannel('com.noryx.mobile/native');
  static const _voiceAudioChannel = EventChannel('com.noryx.mobile/voice_audio');
  static const _wakeOverlayChannel = EventChannel('com.noryx.mobile/wake_events');

  Stream<Object?> get voiceCaptureEvents => _voiceAudioChannel.receiveBroadcastStream();
  Stream<Object?> get wakeOverlayEvents => _wakeOverlayChannel.receiveBroadcastStream();
  Stream<VoiceAudioFrame> get voiceAudioFrames => voiceCaptureEvents
      .where((event) => event is Map && event['type'] == 'audio')
      .map(VoiceAudioFrame.fromEvent);

  Future<void> playPcm({required List<double> samples, required int sampleRate}) =>
      _channel.invokeMethod<void>('playPcm', {'samples': samples, 'sampleRate': sampleRate});
  Future<void> playPcm16({required Uint8List pcm16, required int sampleRate}) =>
      _channel.invokeMethod<void>('playPcm16', {'pcm16': pcm16, 'sampleRate': sampleRate});
  Future<void> stopPcm() => _channel.invokeMethod<void>('stopPcm');
  Future<bool> speakOfflineSystemTts({
    required String text,
    String langTag = '',
    double speed = 1.0,
  }) async =>
      await _channel.invokeMethod<bool>('speakOfflineSystemTts', {
        'text': text,
        'langTag': langTag,
        'speed': speed,
      }) ??
      false;
  Future<void> stopOfflineSystemTts() => _channel.invokeMethod<void>('stopOfflineSystemTts');
  Future<bool> hasCallPhonePermission() async =>
      await _channel.invokeMethod<bool>('hasCallPhonePermission') ?? false;
  Future<void> placeDirectCall(String number) =>
      _channel.invokeMethod<void>('placeDirectCall', {'number': number});
  Future<bool> setTorch(bool enabled) async =>
      await _channel.invokeMethod<bool>('setTorch', {'enabled': enabled}) ?? false;
  Future<String> playMusic(String query, {String packageName = 'com.vibeflow.music_player'}) async =>
      await _channel.invokeMethod<String>('playMusic', {
        'query': query,
        'packageName': packageName,
      }) ??
      'launched_only';
  Future<void> triggerWakeOverlay({String label = 'Hey NORYX'}) =>
      _channel.invokeMethod<void>('triggerWakeOverlay', {'label': label});
  Future<void> dismissWakeOverlay() => _channel.invokeMethod<void>('dismissWakeOverlay');

  /// Cancels only the high-priority wake notification (6401) without hiding an
  /// active background overlay pill that is displaying the spoken reply.
  Future<void> cancelWakeNotification() async {
    try {
      await _channel.invokeMethod<void>('cancelWakeNotification');
    } on PlatformException {
      // Best-effort cleanup.
    } on MissingPluginException {
      // Ignored in unit tests.
    }
  }

  /// Updates the lightweight native overlay pill without stealing focus or
  /// launching `MainActivity`. Never throws in tests/headless contexts.
  Future<void> updateOverlayState({
    required String state,
    required String text,
    int? autoHideMs,
  }) async {
    try {
      await _channel.invokeMethod<void>('updateOverlayState', {
        'state': state,
        'text': text,
        'autoHideMs': ?autoHideMs,
      });
    } on PlatformException {
      // Best-effort UI feedback; never disrupt voice capture.
    } on MissingPluginException {
      // Ignored in unit tests.
    }
  }

  /// Hides the native overlay pill cleanly.
  Future<void> hideWakeOverlay() async {
    try {
      await _channel.invokeMethod<void>('hideWakeOverlay');
    } on PlatformException {
      // Best-effort hide; never block cleanup.
    } on MissingPluginException {
      // Ignored in unit tests.
    }
  }

  /// Returns whether the device is locked or screen-off. Fails closed (`true`)
  /// on platform/plugin errors so protected actions never execute unguarded.
  Future<bool> isDeviceLocked() async {
    try {
      return await _channel.invokeMethod<bool>('isDeviceLocked') ?? true;
    } on PlatformException {
      return true;
    } on MissingPluginException {
      return true;
    }
  }

  /// Returns whether NORYX currently holds Android's default assistant role.
  Future<bool> isDefaultAssistant() async {
    try {
      return await _channel.invokeMethod<bool>('isDefaultAssistant') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Persists whether the user explicitly armed Hey NORYX.
  Future<void> setArmedPref(bool armed) async {
    try {
      await _channel.invokeMethod<void>('setArmedPref', {'armed': armed});
    } on PlatformException {
      // Best-effort persistence.
    } on MissingPluginException {
      // Ignored in unit tests.
    }
  }

  /// Reads whether the user last left Hey NORYX armed.
  Future<bool> getArmedPref() async {
    try {
      return await _channel.invokeMethod<bool>('getArmedPref') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Posts a non-looping notification prompting the user to re-arm Hey NORYX.
  Future<void> showRearmNotification(String reason) async {
    try {
      await _channel.invokeMethod<void>('showRearmNotification', {'reason': reason});
    } on PlatformException {
      // Best-effort notification.
    } on MissingPluginException {
      // Ignored in unit tests.
    }
  }

  /// Writes one sanitized diagnostic line to Android logcat under tag
  /// `"NORYX-VOICE"` (truncated to <= 400 chars). Never throws.
  Future<void> logVoiceDiag(String msg) async {
    final sanitized = msg.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
    final bounded = sanitized.length > 400 ? sanitized.substring(0, 400) : sanitized;
    try {
      await _channel.invokeMethod<void>('logVoiceDiag', {'msg': bounded});
    } on PlatformException {
      // Diagnostics must never disrupt voice capture or tests.
    } on MissingPluginException {
      // Ignored in headless / unit-test environments without native plugin.
    }
  }

  /// Reads native microphone and wake diagnostic counters. Returns `null` if
  /// the native handler is unavailable or fails.
  Future<VoiceDiagCounters?> getVoiceDiagCounters() async {
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>('getVoiceDiagCounters');
      if (map == null) return null;
      return (
        framesRead: (map['framesRead'] as num?)?.toInt() ?? 0,
        rms: (map['rms'] as num?)?.toDouble() ?? 0.0,
        peak: (map['peak'] as num?)?.toDouble() ?? 0.0,
        zeroFrames: (map['zeroFrames'] as num?)?.toInt() ?? 0,
        audioSource: '${map['audioSource'] ?? 'unknown'}',
        isClientSilenced: map['isClientSilenced'] is bool ? map['isClientSilenced'] as bool : null,
        overflowCount: (map['overflowCount'] as num?)?.toInt() ?? 0,
        droppedNoSink: (map['droppedNoSink'] as num?)?.toInt() ?? 0,
        activityResumed: map['activityResumed'] == true,
      );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
  Future<({
    bool canUseFullScreenIntent,
    bool ignoringBatteryOptimizations,
    bool canScheduleExactAlarms,
    bool accessibilityEnabled,
    bool canDrawOverlays,
  })> getBackgroundReadiness() async {
    final map = await _channel.invokeMapMethod<String, dynamic>('getBackgroundReadiness');
    return (
      canUseFullScreenIntent: map?['canUseFullScreenIntent'] == true,
      ignoringBatteryOptimizations: map?['ignoringBatteryOptimizations'] == true,
      canScheduleExactAlarms: map?['canScheduleExactAlarms'] != false,
      accessibilityEnabled: map?['accessibilityEnabled'] == true,
      canDrawOverlays: map?['canDrawOverlays'] == true,
    );
  }
  Future<void> updateVoiceNotification({required String title, required String text}) =>
      _channel.invokeMethod<void>('updateVoiceNotification', {'title': title, 'text': text});
  Future<void> openBatterySettings() => _channel.invokeMethod<void>('openBatterySettings');
  Future<void> openExactAlarmSettings() => _channel.invokeMethod<void>('openExactAlarmSettings');
  Future<void> openOverlaySettings() => _channel.invokeMethod<void>('openOverlaySettings');
  Future<void> openAssistantSettings() => _channel.invokeMethod<void>('openAssistantSettings');
  Future<void> openFullScreenIntentSettings() =>
      _channel.invokeMethod<void>('openFullScreenIntentSettings');

  Future<void> startVoiceCapture({required String captureId}) =>
      _channel.invokeMethod<void>('startVoiceCapture', {'captureId': captureId});
  Future<bool> stopVoiceCapture({required String captureId}) async =>
      await _channel.invokeMethod<bool>('stopVoiceCapture', {'captureId': captureId}) ?? false;

  Future<DeviceSnapshot> getDeviceInfo() async {
    final value = await _channel.invokeMapMethod<String, dynamic>('getDeviceInfo');
    if (value == null) throw PlatformException(code: 'DEVICE_INFO_EMPTY', message: 'Android returned no device information.');
    return DeviceSnapshot.fromMap(value);
  }

  /// Computes SHA-256 using Android's native hardware-accelerated MessageDigest
  /// (OpenSSL/BoringSSL ARM64 SHA2 instructions — ~300x faster than pure Dart).
  /// Restricted strictly to files inside NORYX app-private storage.
  Future<String> sha256File(String path) async {
    final hex = await _channel.invokeMethod<String>('sha256File', {'path': path});
    if (hex == null || hex.length != 64) {
      throw PlatformException(code: 'HASH_INVALID', message: 'Native SHA-256 returned an invalid digest.');
    }
    return hex;
  }

  /// Returns live status for the offline models packaged inside the APK.
  /// Keys: `bundleVersion`, `installed`, `installing`, `progressBytes`,
  /// `totalBytes`, `currentModel`, `error`, `modelCount`, `manifestPath`.
  Future<Map<String, Object?>> getBundledModelsStatus() async {
    final map = await _channel.invokeMapMethod<String, dynamic>('getBundledModelsStatus');
    return Map<String, Object?>.from(map ?? const <String, Object?>{});
  }

  /// Starts an idempotent background install of bundled offline models from
  /// APK assets into `context.filesDir` (`getApplicationSupportDirectory()`).
  /// Returns immediately with the status map; poll [getBundledModelsStatus]
  /// for progress.
  Future<Map<String, Object?>> installBundledModels() async {
    final map = await _channel.invokeMapMethod<String, dynamic>('installBundledModels');
    return Map<String, Object?>.from(map ?? const <String, Object?>{});
  }

  Future<void> launchApp(String packageName) => _channel.invokeMethod<void>('launchApp', {'packageName': packageName});

  /// Resolves and launches ANY installed launcher app by spoken name (with
  /// fuzzy typo matching). Returns the matched app label or null if not found.
  Future<String?> launchAppByName(String query) =>
      _channel.invokeMethod<String>('launchAppByName', {'query': query});

  Future<List<ContactMatch>> resolveContacts(String query) async {
    final rows = await _channel.invokeListMethod<dynamic>('resolveContacts', {'query': query});
    return (rows ?? const []).map((row) => ContactMatch.fromMap(Map<dynamic, dynamic>.from(row as Map))).toList();
  }

  Future<void> openDialer(String number) => _channel.invokeMethod<void>('openDialer', {'number': number});
  Future<void> openSettings(String section) => _channel.invokeMethod<void>('openSettings', {'section': section});
  Future<void> openAccessibilitySettings() => _channel.invokeMethod<void>('openAccessibilitySettings');
  Future<String> readScreenText() async => await _channel.invokeMethod<String>('readScreenText') ?? '';

  /// Returns a compact numbered Skydive-style accessibility tree:
  /// `APP: <labelOrPkg>\n[1] role:label\n...` (max 45 nodes, <= 2500 chars).
  /// Skips password fields and masks OTP/card-like inputs.
  Future<String> getScreenTree() async => await _channel.invokeMethod<String>('getScreenTree') ?? '';

  /// Executes a safe UI action (`tap`, `type`, `scroll`, `back`) against the
  /// most recent accessibility snapshot. Throws `PlatformException` with code
  /// `CONFIRMATION_REQUIRED` on sensitive tap labels, `SENSITIVE_INPUT_BLOCKED`
  /// on password/OTP/card inputs, or `ACCESSIBILITY_DISABLED` when disabled.
  Future<String> performUiAction({
    required String action,
    int? nodeId,
    String? text,
    String? direction,
  }) async =>
      await _channel.invokeMethod<String>('performUiAction', {
        'action': action,
        'nodeId': nodeId,
        'text': text,
        'direction': direction,
      }) ??
      'error';

  /// Executes safe device controls (`volume_up`, `volume_down`, `mute`,
  /// `media_pause`, `media_resume`, `media_next`, `media_prev`,
  /// `brightness_up`, `brightness_down`) without requesting extra permissions.
  Future<String> deviceControl(String control) async =>
      await _channel.invokeMethod<String>('deviceControl', {'control': control}) ??
      'Unsupported device control.';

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
