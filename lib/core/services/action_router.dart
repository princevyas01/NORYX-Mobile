import 'package:flutter/services.dart';

import '../models/noryx_state.dart';
import '../storage/noryx_database.dart';
import 'action_security_service.dart';
import 'android_bridge.dart';
import 'gemini_service.dart';
import 'runtime_journal.dart';

typedef ActionAuditWriter = Future<void> Function(
  String event,
  Map<String, Object?> details,
);

typedef SavedContactLookup = Future<List<SavedContact>> Function(String query);
typedef DirectCallPermissionChecker = Future<bool> Function();

class ActionResult {
  const ActionResult({
    required this.message,
    this.handled = true,
    this.requiresCallConfirmation = false,
    this.contacts = const [],
    this.callConfirmation,
    this.fromSavedContacts = false,
    this.directCallEligible = false,
    this.data,
  });

  final String message;
  final bool handled;
  final bool requiresCallConfirmation;
  final List<ContactMatch> contacts;
  final PendingCallConfirmation? callConfirmation;
  final bool fromSavedContacts;
  final bool directCallEligible;
  final Object? data;
}

class ActionRouter {
  ActionRouter({
    AndroidBridge? bridge,
    ActionSecurityService? security,
    ActionAuditWriter? auditWriter,
    SavedContactLookup? savedContactLookup,
    DirectCallPermissionChecker? directCallPermissionChecker,
  })  : _bridge = bridge ?? AndroidBridge(),
        _security = security ?? ActionSecurityService(),
        _auditWriter = auditWriter ?? _writeAudit,
        _savedContactLookup = savedContactLookup ?? _defaultSavedContactLookup,
        _directCallPermissionChecker =
            directCallPermissionChecker ?? (() => (bridge ?? AndroidBridge()).hasCallPhonePermission());

  final AndroidBridge _bridge;
  final ActionSecurityService _security;
  final ActionAuditWriter _auditWriter;
  final SavedContactLookup _savedContactLookup;
  final DirectCallPermissionChecker _directCallPermissionChecker;

  static Future<List<SavedContact>> _defaultSavedContactLookup(String query) async {
    if (!NoryxDatabase.instance.isOpen) return const [];
    return NoryxDatabase.instance.findSavedContacts(query);
  }

  static const _apps = <String, String>{
    'whatsapp': 'com.whatsapp',
    'whats app': 'com.whatsapp',
    'wa': 'com.whatsapp',
    'youtube': 'com.google.android.youtube',
    'you tube': 'com.google.android.youtube',
    'yt': 'com.google.android.youtube',
    'chrome': 'com.android.chrome',
    'google chrome': 'com.android.chrome',
    'browser': 'com.android.chrome',
    'gmail': 'com.google.android.gm',
    'g mail': 'com.google.android.gm',
    'email': 'com.google.android.gm',
    'emails': 'com.google.android.gm',
    'mail': 'com.google.android.gm',
    'maps': 'com.google.android.apps.maps',
    'google maps': 'com.google.android.apps.maps',
    'photos': 'com.google.android.apps.photos',
    'google photos': 'com.google.android.apps.photos',
    'gallery': 'com.google.android.apps.photos',
    'messages': 'com.google.android.apps.messaging',
    'sms': 'com.google.android.apps.messaging',
    'phone': 'com.google.android.dialer',
    'dialer': 'com.google.android.dialer',
    'spinwave': 'com.vibeflow.music_player',
    'spin wave': 'com.vibeflow.music_player',
    'music': 'com.vibeflow.music_player',
    'music player': 'com.vibeflow.music_player',
    'my music': 'com.vibeflow.music_player',
    'my music player': 'com.vibeflow.music_player',
    'settings': 'android.settings.SETTINGS',
  };

  /// Cleans Whisper transcription artifacts, leading wake phrase, polite
  /// fillers, and trailing punctuation so spoken commands match deterministically.
  static String normalizeSpokenCommand(String raw) {
    var text = raw.trim();
    if (text.isEmpty) return '';
    // Strip bracketed/parenthesized Whisper noise tags like [BLANK_AUDIO], (music)
    // while preserving numeric area codes such as +91 (98765) 43210.
    text = text.replaceAll(RegExp(r'\[[A-Za-z_][^\]]*\]|\([A-Za-z][^\)]*\)'), ' ');
    // Collapse whitespace.
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    // Strip leading wake phrase ("Hey Jarvis,", "Jarvis,", "Hey NORYX,", "OK Noryx").
    text = text.replaceFirst(
      RegExp(r'^(?:hey|hi|hello|ok|okay)\s+(?:jarvis|jervis|charvis|jarwis|noryx|norix|norax|naricks|narek|nori)\s*[,.:;!?-]*\s*', caseSensitive: false),
      '',
    );
    text = text.replaceFirst(
      RegExp(r'^(?:jarvis|jervis|charvis|jarwis|noryx|norix|norax)\s*[,.:;!?-]+\s*', caseSensitive: false),
      '',
    );
    // Strip repeated polite English/Hinglish/Marathi filler prefixes & trailing particles.
    final leadFiller = RegExp(
      r'^(?:hey|hi|ok|okay|please|kindly|can you|could you|would you|will you|just|yaar|bhai|arre|are|bro|sun|suno|zara|thoda|ek kaam kar)\b\s*[,.:;!?-]*\s*',
      caseSensitive: false,
    );
    var prevText = '';
    while (text != prevText) {
      prevText = text;
      text = text.replaceFirst(leadFiller, '');
    }
    final trailFiller = RegExp(
      r'\s+(?:please|yaar|bhai|na|bro|zara)$',
      caseSensitive: false,
    );
    prevText = '';
    while (text != prevText) {
      prevText = text;
      text = text.replaceFirst(trailFiller, '');
    }
    // Strip leading/trailing quotes and punctuation.
    text = text.replaceAll(RegExp(r'^[“”"\x27.,!?;:\s-]+|[“”"\x27.,!?;:\s-]+$'), '').trim();
    // Strip stray comma right after Whisper command verb ("Play, Kesariya." -> "Play Kesariya").
    text = text.replaceFirstMapped(
      RegExp(r'^(play|open|launch|start|call|phone|dial|ring)[,;:]+\s+', caseSensitive: false),
      (m) => '${m.group(1)} ',
    );
    // Normalize Hinglish/Marathi "torch/flashlight/light jalao | band karo".
    if (RegExp(r'^(?:torch|flashlight|flash|light)\s+(?:jalao|chalu karo|chalu kar|on karo|on kar|lav)$', caseSensitive: false).hasMatch(text)) {
      return 'turn on flashlight';
    }
    if (RegExp(r'^(?:torch|flashlight|flash|light)\s+(?:band karo|band kar|bujhao|off karo|off kar)$', caseSensitive: false).hasMatch(text)) {
      return 'turn off flashlight';
    }
    // Normalize Hinglish/Marathi "X ko/la [zara] call/phone/dial [karo/kar/laga/lagao]".
    final hinglishCall = RegExp(
      r'^(.+?)\s+(?:ko|la)\s+(?:zara\s+|thoda\s+)?(?:call|phone|dial|ring)\s*(?:karo|kara|karna|kar|laga|lagao|laga do|lagana)?$',
      caseSensitive: false,
    ).firstMatch(text);
    if (hinglishCall != null) {
      return 'call ${hinglishCall.group(1)!.trim()}';
    }
    // Keep Hinglish/Marathi device-control phrases intact so generic
    // open/play rewrites below never swallow them as app or song names.
    if (_matchDeviceControl(text.toLowerCase()) != null) {
      return text;
    }
    // Normalize Hinglish/Marathi "X [zara] kholo / khol do / open kar / chalu karo" -> "open X".
    final hinglishOpen = RegExp(
      r'^(.+?)\s+(?:zara\s+|thoda\s+)?(?:kholo|khol do|khol|open karo|open kar|chalu karo|chalu kar|start karo|start kar)$',
      caseSensitive: false,
    ).firstMatch(text);
    if (hinglishOpen != null) {
      return 'open ${hinglishOpen.group(1)!.trim()}';
    }
    // Normalize Hinglish "gaana baja X" / "X bajao / chalao / lagao / play karo" -> "play X".
    final hinglishLeadPlay = RegExp(
      r'^(?:gaana|gana|song|music)\s+(?:baja|bajao|chalao|lagao|play)\s+(.+)$',
      caseSensitive: false,
    ).firstMatch(text);
    if (hinglishLeadPlay != null) {
      return 'play ${hinglishLeadPlay.group(1)!.trim()}';
    }
    final hinglishPlay = RegExp(
      r'^(.+?)\s+(?:bajao|baja|baja do|chalao|lagao|play karo|play kar)$',
      caseSensitive: false,
    ).firstMatch(text);
    if (hinglishPlay != null) {
      return 'play ${hinglishPlay.group(1)!.trim()}';
    }
    // Normalize Hinglish "note likh / likh lo X" -> "create a note X".
    final hinglishNote = RegExp(
      r'^(?:note\s+likh(?:\s+lo|\s+do)?|likh\s+lo|yaad\s+rakhna)\s+(.+)$',
      caseSensitive: false,
    ).firstMatch(text);
    if (hinglishNote != null) {
      return 'create a note ${hinglishNote.group(1)!.trim()}';
    }
    return text;
  }

  static Future<void> _writeAudit(
    String event,
    Map<String, Object?> details,
  ) => RuntimeJournal.instance.recordRequired(event, details);

  /// Policy decisions are durably logged without command text, contact names,
  /// phone numbers, email content or screen contents. A journal failure blocks
  /// the action instead of silently bypassing the audit boundary.
  Future<void> _recordDenied(
    ActionPrincipal principal,
    ActionCapability capability,
  ) => _auditWriter('action_denied', {
        'principal': principal.name,
        'capability': capability.name,
      });

  Future<void> _authorize(
    ActionPrincipal principal,
    ActionCapability capability,
  ) async {
    try {
      _security.requireAllowed(
        principal: principal,
        capability: capability,
      );
    } on ActionSecurityException {
      await _recordDenied(principal, capability);
      rethrow;
    }

    // This required write completes before any local/native side effect.
    await _auditWriter('action_authorized', {
      'principal': principal.name,
      'capability': capability.name,
    });
  }

  Future<void> _handoff(
    ActionPrincipal principal,
    ActionCapability capability,
    Future<void> Function() operation,
  ) async {
    try {
      await operation();
    } catch (error) {
      await _recordOutcomeFailure(principal, capability, error);
      rethrow;
    }
    await _recordOutcomeSuccess(principal, capability);
  }

  Future<T> _perform<T>(
    ActionPrincipal principal,
    ActionCapability capability,
    Future<T> Function() operation,
  ) async {
    late final T result;
    try {
      result = await operation();
    } catch (error) {
      await _recordOutcomeFailure(principal, capability, error);
      rethrow;
    }
    await _recordOutcomeSuccess(principal, capability);
    return result;
  }

  Future<void> _recordOutcomeFailure(
    ActionPrincipal principal,
    ActionCapability capability,
    Object error,
  ) async {
    try {
      await _auditWriter('action_handoff_failed', {
        'principal': principal.name,
        'capability': capability.name,
        'errorType': error.runtimeType.toString(),
      });
    } catch (_) {
      // Keep the original operation error if the outcome log also fails.
    }
  }

  Future<void> _recordOutcomeSuccess(
    ActionPrincipal principal,
    ActionCapability capability,
  ) async {
    try {
      await _auditWriter('action_handoff_succeeded', {
        'principal': principal.name,
        'capability': capability.name,
      });
    } catch (_) {
      // The operation has completed; it cannot be rolled back by a log error.
    }
  }

  Future<ActionResult> execute(
    String raw, {
    required ActionPrincipal principal,
    bool allowInstantSavedDirectCall = false,
  }) =>
      GeminiService.runWithPrivacyLock(
        () => _executeLocked(
          raw,
          principal: principal,
          allowInstantSavedDirectCall: allowInstantSavedDirectCall,
        ),
      );

  Future<ActionResult> _executeLocked(
    String raw, {
    required ActionPrincipal principal,
    bool allowInstantSavedDirectCall = false,
  }) async {
    final command = normalizeSpokenCommand(raw);
    if (command.isEmpty) {
      return const ActionResult(message: 'Enter a command.');
    }
    final lower = command.toLowerCase();

    // Instant <5 ms offline responses for everyday clock & small-talk phrases
    // so common queries never wait on the local LLM.
    if (RegExp(r'^(?:hi|hello|hey|yo|good\s+(?:morning|afternoon|evening)|namaste)$').hasMatch(lower)) {
      return const ActionResult(message: 'Hey! I am listening. How can I help?');
    }
    if (RegExp(r'^(?:thanks|thank you|thx|cheers|shukriya|dhanyavad)$').hasMatch(lower)) {
      return const ActionResult(message: 'You are welcome.');
    }
    if (RegExp(r'^(?:how are you|how r u|kaise ho)$').hasMatch(lower)) {
      return const ActionResult(message: 'Doing great and running locally on your phone. What do you need?');
    }
    if (RegExp(r'^(?:who are you|what is your name|what\x27s your name)$').hasMatch(lower)) {
      return const ActionResult(message: 'I am NORYX, your private offline assistant.');
    }
    if (RegExp(r'^(?:what can you do|help|commands|scripts)$').hasMatch(lower)) {
      return const ActionResult(
        message: 'Instant offline commands: open apps, play music on SpinWave, call saved contacts, check battery, RAM, storage, phone status, morning briefing, sleep mode, time, date, flashlight, save or search notes, and read screen. Anything else runs on your local AI model.',
      );
    }
    if (RegExp(r'^(?:good night|sleep mode|night mode)$').hasMatch(lower)) {
      await _authorize(principal, ActionCapability.openAndroidSettings);
      try {
        await _bridge.setTorch(false);
      } catch (_) {}
      return const ActionResult(message: 'Good night. Flashlight is off and NORYX is standing by locally.');
    }
    if (RegExp(r'^(?:morning briefing|daily briefing|brief me|daily summary|status report|phone status|system status|device info|phone specs)$').hasMatch(lower)) {
      await _authorize(principal, ActionCapability.readDeviceDiagnostics);
      final device = await _perform(
        principal,
        ActionCapability.readDeviceDiagnostics,
        _bridge.getDeviceInfo,
      );
      final now = DateTime.now();
      final hour12 = now.hour == 0 ? 12 : (now.hour > 12 ? now.hour - 12 : now.hour);
      final minStr = now.minute.toString().padLeft(2, '0');
      final period = now.hour >= 12 ? 'PM' : 'AM';
      final availGb = (device.availableRamBytes / (1024 * 1024 * 1024)).toStringAsFixed(1);
      final totalGb = (device.totalRamBytes / (1024 * 1024 * 1024)).toStringAsFixed(1);
      final freeStorageGb = (device.freeStorageBytes / (1024 * 1024 * 1024)).toStringAsFixed(1);
      final bat = device.batteryPercent < 0 ? 'unknown' : '${device.batteryPercent} percent';
      return ActionResult(
        message: 'It is $hour12:$minStr $period. Battery is $bat. Free RAM is $availGb of $totalGb gigabytes, and free storage is $freeStorageGb gigabytes.',
        data: device,
      );
    }
    if (RegExp(r'^(?:check (?:my )?(?:ram|memory)|free ram|how much ram|ram kitna(?: free)? hai|memory status)$').hasMatch(lower)) {
      await _authorize(principal, ActionCapability.readDeviceDiagnostics);
      final device = await _perform(
        principal,
        ActionCapability.readDeviceDiagnostics,
        _bridge.getDeviceInfo,
      );
      final availGb = (device.availableRamBytes / (1024 * 1024 * 1024)).toStringAsFixed(1);
      final totalGb = (device.totalRamBytes / (1024 * 1024 * 1024)).toStringAsFixed(1);
      return ActionResult(
        message: 'You have $availGb gigabytes of free RAM out of $totalGb gigabytes.',
        data: device,
      );
    }
    if (RegExp(r'^(?:check (?:my )?storage|free storage|how much storage|how much space(?: is left)?|space left|storage status)$').hasMatch(lower)) {
      await _authorize(principal, ActionCapability.readDeviceDiagnostics);
      final device = await _perform(
        principal,
        ActionCapability.readDeviceDiagnostics,
        _bridge.getDeviceInfo,
      );
      final freeStorageGb = (device.freeStorageBytes / (1024 * 1024 * 1024)).toStringAsFixed(1);
      return ActionResult(
        message: 'You have $freeStorageGb gigabytes of free storage.',
        data: device,
      );
    }
    if (RegExp(r'^(?:what(?:\x27s| is) the time|what time(?: is it)?|tell me the time|current time|time|time kya hua|kitne baje hai)$').hasMatch(lower)) {
      final now = DateTime.now();
      final hour12 = now.hour == 0 ? 12 : (now.hour > 12 ? now.hour - 12 : now.hour);
      final minStr = now.minute.toString().padLeft(2, '0');
      final period = now.hour >= 12 ? 'PM' : 'AM';
      return ActionResult(message: 'It is $hour12:$minStr $period.');
    }
    if (RegExp(r'^(?:what(?:\x27s| is) (?:the |today(?:\x27s)? )?(?:date|day)|today(?:\x27s)? (?:date|day)|what day is (?:it|today)|date|day|aaj kya date hai|aaj kaun sa din hai)$').hasMatch(lower)) {
      final now = DateTime.now();
      const days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
      const months = [
        'January', 'February', 'March', 'April', 'May', 'June',
        'July', 'August', 'September', 'October', 'November', 'December',
      ];
      return ActionResult(
        message: 'Today is ${days[now.weekday - 1]}, ${months[now.month - 1]} ${now.day}.',
      );
    }

    final torchOn = RegExp(
      r'^(?:turn|switch)\s+on\s+(?:the\s+)?(?:torch|flashlight|flash)$|^(?:torch|flashlight)\s+on$',
      caseSensitive: false,
    ).hasMatch(command);
    final torchOff = RegExp(
      r'^(?:turn|switch)\s+off\s+(?:the\s+)?(?:torch|flashlight|flash)$|^(?:torch|flashlight)\s+off$',
      caseSensitive: false,
    ).hasMatch(command);
    if (torchOn || torchOff) {
      await _authorize(principal, ActionCapability.openAndroidSettings);
      try {
        await _handoff(
          principal,
          ActionCapability.openAndroidSettings,
          () => _bridge.setTorch(torchOn),
        );
        return ActionResult(message: torchOn ? 'Flashlight is on.' : 'Flashlight is off.');
      } on PlatformException catch (error) {
        return ActionResult(
          message: error.message ?? 'Grant Camera permission (flashlight only) in Permissions first.',
        );
      }
    }

    final deviceControl = _matchDeviceControl(lower);
    if (deviceControl != null) {
      await _authorize(principal, ActionCapability.openAndroidSettings);
      try {
        final message = await _perform(
          principal,
          ActionCapability.openAndroidSettings,
          () => _bridge.deviceControl(deviceControl),
        );
        return ActionResult(message: message);
      } on PlatformException catch (error) {
        return ActionResult(
          message: error.message ?? 'Unable to apply that device control right now.',
        );
      }
    }

    // External music player (SpinWave: com.vibeflow.music_player) playback handoff.
    final musicPlay = RegExp(
      r'^(?:(?:go to|open)\s+(?:the\s+|my\s+)?(?:music(?:\s+player)?|spin\s*wave)\s+(?:and\s+)?)?play\s+(?:the\s+|a\s+)?(?:song\s+|music\s+|track\s+)?(.+?)(?:\s+(?:on|in)\s+(?:the\s+|my\s+)?(?:music(?:\s+player)?|spin\s*wave))?$',
      caseSensitive: false,
    ).firstMatch(command);
    if (musicPlay != null) {
      final rawQuery = musicPlay.group(1)!.replaceAll(RegExp(r'[.,!?;:]+$'), '').trim();
      final query = (rawQuery.toLowerCase() == 'music' || rawQuery.toLowerCase() == 'a song' || rawQuery.toLowerCase() == 'song')
          ? ''
          : rawQuery;
      await _authorize(principal, ActionCapability.launchAllowlistedApp);
      try {
        final mode = await _perform(
          principal,
          ActionCapability.launchAllowlistedApp,
          () => _bridge.playMusic(query),
        );
        if (query.isEmpty) {
          return const ActionResult(message: 'Opening SpinWave.');
        }
        if (mode == 'intent_sent') {
          return ActionResult(message: 'Playing $query on SpinWave.');
        }
        return ActionResult(
          message:
              'Opening SpinWave for $query.',
        );
      } on PlatformException catch (error) {
        return ActionResult(
          message: error.message ?? 'SpinWave music player is not installed on this phone.',
        );
      }
    }

    final open = RegExp(
      r'^(?:open|launch|start)\s+(?:the\s+)?(?:app\s+)?(.+?)(?:\s+app)?$',
      caseSensitive: false,
    ).firstMatch(command);
    if (open != null) {
      final target = open.group(1)!.trim().toLowerCase();
      final package = _apps[target];
      await _authorize(principal, ActionCapability.launchAllowlistedApp);
      if (package == 'android.settings.SETTINGS') {
        await _handoff(
          principal,
          ActionCapability.launchAllowlistedApp,
          () => _bridge.openSettings('general'),
        );
        return const ActionResult(message: 'Opening settings.');
      }
      if (package != null) {
        await _handoff(
          principal,
          ActionCapability.launchAllowlistedApp,
          () => _bridge.launchApp(package),
        );
        return ActionResult(message: 'Opening $target.');
      }
      // Fuzzy-launch ANY installed launcher app on the phone (Instagram,
      // Telegram, Spotify, Calculator, Camera, Paytm, etc.) without an LLM.
      final launchedLabel = await _perform<String?>(
        principal,
        ActionCapability.launchAllowlistedApp,
        () => _bridge.launchAppByName(target),
      );
      if (launchedLabel != null && launchedLabel.isNotEmpty) {
        return ActionResult(message: 'Opening $launchedLabel.');
      }
      return ActionResult(
        message: 'I couldn’t find an installed app named "$target".',
      );
    }

    final noteCreate = RegExp(
      r'^(?:create|add|save)\s+(?:a\s+)?note(?:\s+(?:about|that|called|titled))?\s*(.*)$',
      caseSensitive: false,
    ).firstMatch(command);
    final remember = RegExp(
      r'^remember\s+that\s+(.+)$',
      caseSensitive: false,
    ).firstMatch(command);
    if (noteCreate != null || remember != null) {
      final noteBody = (remember?.group(1) ?? noteCreate?.group(1) ?? '').trim();
      if (noteBody.isEmpty) {
        return const ActionResult(
          message:
              'Open Notes to create an empty draft, or say “create a note about …” with the note content.',
        );
      }

      await _authorize(principal, ActionCapability.createLocalNote);
      final title = noteBody.length <= 48
          ? noteBody
          : '${noteBody.substring(0, 45)}…';
      await _handoff(
        principal,
        ActionCapability.createLocalNote,
        () => NoryxDatabase.instance.saveNote(
          title: title,
          body: noteBody,
        ),
      );
      return const ActionResult(
        message: 'Saved locally in Notes. No cloud request was made.',
      );
    }

    final noteSearch = RegExp(
      r'^(?:find|search|show)\s+(?:my\s+)?notes?(?:\s+(?:for|about|containing))?\s*(.*)$',
      caseSensitive: false,
    ).firstMatch(command);
    if (noteSearch != null) {
      await _authorize(principal, ActionCapability.searchLocalNotes);
      final query = noteSearch.group(1)?.trim() ?? '';
      final rows = await _perform(
        principal,
        ActionCapability.searchLocalNotes,
        () => NoryxDatabase.instance.searchNotes(query),
      );
      if (rows.isEmpty) {
        return const ActionResult(message: 'No matching local notes found.');
      }
      final summary = rows
          .take(8)
          .map((row) => '• ${row['title']}\n${row['body']}')
          .join('\n\n');
      return ActionResult(
        message: 'Found ${rows.length} local note(s):\n$summary',
      );
    }

    if (lower == 'battery' ||
        lower.contains('battery status') ||
        lower.contains('battery level') ||
        lower.contains('battery percentage') ||
        lower.contains('how much battery') ||
        lower.contains('how much charge') ||
        lower.contains('kitni battery') ||
        lower.contains('check my battery')) {
      await _authorize(principal, ActionCapability.readDeviceDiagnostics);
      final device = await _perform(
        principal,
        ActionCapability.readDeviceDiagnostics,
        _bridge.getDeviceInfo,
      );
      final battery = device.batteryPercent < 0
          ? 'I couldn’t read your battery level right now.'
          : 'Your battery is at ${device.batteryPercent} percent.';
      return ActionResult(
        message: battery,
        data: device,
      );
    }

    if (lower == 'read the screen' ||
        lower == 'read screen' ||
        lower == 'summarize screen') {
      await _authorize(principal, ActionCapability.readAccessibleScreen);
      try {
        final text = await _perform(
          principal,
          ActionCapability.readAccessibleScreen,
          _bridge.readScreenText,
        );
        return ActionResult(
          message: text.isEmpty
              ? 'No readable text was exposed by the current screen. Check whether NORYX Accessibility is enabled.'
              : text,
        );
      } on PlatformException catch (error) {
        return ActionResult(
          message: error.message ??
              'Enable NORYX Accessibility in Android Settings first.',
        );
      }
    }

    final call = RegExp(
      r'^(?:call|phone|dial|ring)\s+(?:to\s+)?(?:my\s+)?(.+)$',
      caseSensitive: false,
    ).firstMatch(command);
    if (call != null) {
      await _authorize(principal, ActionCapability.requestPhoneDialer);
      final query = call.group(1)!.replaceAll(RegExp(r'[.,!?;:]+$'), '').trim();
      if (query.isEmpty ||
          query.length > ActionSecurityService.maximumQueryCharacters) {
        await _recordDenied(principal, ActionCapability.requestPhoneDialer);
        return const ActionResult(
          message: 'Call request is empty or too long. No call was placed.',
        );
      }

      List<ContactMatch> candidates;
      var fromSavedContacts = false;
      var directCallEligible = false;
      if (RegExp(r'^\+?[0-9][0-9\s().-]{5,}$').hasMatch(query)) {
        final digits = query.replaceAll(RegExp(r'[^0-9]'), '');
        if (digits.length < 6 || digits.length > 15) {
          await _recordDenied(principal, ActionCapability.requestPhoneDialer);
          return const ActionResult(
            message:
                'The requested phone number must contain between 6 and 15 digits. No call was placed.',
          );
        }
        candidates = [
          ContactMatch(
            id: 'number',
            name: query,
            number: query.startsWith('+') ? '+$digits' : digits,
          ),
        ];
      } else {
        // 1. Check user-added in-app Quick Contacts FIRST (no ContactsContract scan).
        final saved = await _savedContactLookup(query);
        if (saved.isNotEmpty) {
          fromSavedContacts = true;
          directCallEligible = saved.every((c) => c.directCallAllowed);
          candidates = saved
              .map((c) => ContactMatch(
                    id: 'saved-${c.id}',
                    name: c.name,
                    number: c.phoneNumber,
                  ))
              .toList(growable: false);
        } else {
          // 2. Fallback to Android Contacts only if nothing matched in Quick Contacts.
          try {
            candidates = await _bridge.resolveContacts(query);
          } on PlatformException {
            return ActionResult(
              message:
                  'No saved contact named "$query". Add $query in Quick Contacts inside NORYX for fast calling.',
            );
          }
          if (candidates.isEmpty) {
            return ActionResult(
              message:
                  'No saved contact named "$query". Add $query in Quick Contacts inside NORYX.',
            );
          }
        }
      }

      try {
        final confirmation = _security.createCallConfirmation(
          principal: principal,
          query: query,
          candidates: candidates,
        );
        try {
          await _auditWriter('call_confirmation_issued', {
            'principal': principal.name,
            'capability': ActionCapability.requestPhoneDialer.name,
            'candidateCount': confirmation.contacts.length,
            'fromSavedContacts': fromSavedContacts,
            'expiresInSeconds':
                ActionSecurityService.confirmationLifetime.inSeconds,
          });
        } catch (_) {
          _security.cancelCallConfirmation(
            principal: principal,
            request: confirmation,
          );
          rethrow;
        }
        final target = confirmation.contacts.first;
        final canDirect = directCallEligible && await _directCallPermissionChecker();
        if (allowInstantSavedDirectCall &&
            principal == ActionPrincipal.interactiveUi &&
            fromSavedContacts &&
            confirmation.contacts.length == 1 &&
            canDirect) {
          final authorized = _security.authorizeConfirmedCall(
            principal: principal,
            request: confirmation,
            selected: target,
            userConfirmed: true,
          );
          await _auditWriter('call_confirmation_accepted', {
            'principal': principal.name,
            'capability': ActionCapability.requestPhoneDialer.name,
            'directCall': true,
            'handsFreeSavedContact': true,
          });
          await _handoff(
            principal,
            ActionCapability.requestPhoneDialer,
            () => _bridge.placeDirectCall(authorized.number),
          );
          return ActionResult(
            message: 'Calling ${authorized.name}.',
            requiresCallConfirmation: false,
            fromSavedContacts: true,
            directCallEligible: true,
          );
        }
        final promptMessage = confirmation.contacts.length == 1
            ? (canDirect
                ? 'Call ${target.name}? Say yes or no.'
                : 'Ready to call ${target.name}. Say yes or tap to confirm.')
            : 'I found ${confirmation.contacts.length} matches for $query. Pick one to confirm.';
        return ActionResult(
          message: promptMessage,
          requiresCallConfirmation: true,
          contacts: confirmation.contacts,
          callConfirmation: confirmation,
          fromSavedContacts: fromSavedContacts,
          directCallEligible: canDirect,
        );
      } on ActionSecurityException catch (error) {
        await _recordDenied(principal, ActionCapability.requestPhoneDialer);
        return ActionResult(message: error.message);
      }
    }

    const settings = <String, String>{
      'bluetooth': 'bluetooth',
      'wi-fi': 'wifi',
      'wifi': 'wifi',
      'notifications': 'notifications',
      'app permissions': 'app_permissions',
      'accessibility settings': 'accessibility',
    };
    final settingMatches = settings.entries
        .where((entry) =>
            lower == 'open ${entry.key}' || lower == 'go to ${entry.key}')
        .toList();
    final settingMatch = settingMatches.isEmpty ? null : settingMatches.first;
    if (settingMatch != null) {
      await _authorize(principal, ActionCapability.openAndroidSettings);
      if (settingMatch.value == 'accessibility') {
        await _handoff(
          principal,
          ActionCapability.openAndroidSettings,
          _bridge.openAccessibilitySettings,
        );
      } else {
        await _handoff(
          principal,
          ActionCapability.openAndroidSettings,
          () => _bridge.openSettings(settingMatch.value),
        );
      }
      return ActionResult(message: 'Opened ${settingMatch.key} settings.');
    }

    // Flexible vocabulary/order fallback for scrambled English, Hinglish, and
    // Marathi commands ("agar sentences idhar-udhar ho gaye") so everyday
    // requests execute in <2 ms without needing the LLM.
    final flexible = _rewriteFlexibleIntent(lower);
    if (flexible != null && flexible != lower) {
      return execute(flexible, principal: principal);
    }

    return const ActionResult(
      handled: false,
      message:
          'No local command matched that sentence. Load a local GGUF model for open-ended questions, or explicitly tap Ask Gemini.',
    );
  }

  static String? _matchDeviceControl(String lower) {
    final normalized = lower
        .replaceAll(RegExp(r'[.,!?;:]+$'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (normalized.isEmpty) return null;
    if (RegExp(
      r'^(?:(?:turn|set)\s+(?:the\s+)?(?:volume|sound)\s+up|(?:volume|sound)\s+up|(?:increase|raise)\s+(?:the\s+)?(?:volume|sound(?:\s+level)?)|louder|awaaz\s+badhao|aawaj\s+vadhav|sound\s+thoda\s+tez\s+karo|speaker\s+aawaj\s+jast\s+kar|आवाज़\s+बढ़ाओ)$',
    ).hasMatch(normalized)) {
      return 'volume_up';
    }
    if (RegExp(
      r'^(?:(?:turn|set)\s+(?:the\s+)?(?:volume|sound)\s+down|(?:volume|sound)\s+down|(?:decrease|lower|reduce)\s+(?:the\s+)?(?:volume|sound(?:\s+level)?)|quieter|softer|awaaz\s+kam\s+karo|volume\s+dheere\s+karo|aawaj\s+kami\s+kar|aawaj\s+halu\s+kar|आवाज़\s+कम\s+करो)$',
    ).hasMatch(normalized)) {
      return 'volume_down';
    }
    if (RegExp(
      r'^(?:mute(?:\s+(?:the\s+)?(?:phone|media|audio|sound|volume))?|silence\s+(?:the\s+)?(?:phone|media|audio|sound)|put\s+audio\s+on\s+mute|phone\s+mute\s+karo|phone\s+silent\s+kar|awaaz\s+bilkul\s+band\s+karo)$',
    ).hasMatch(normalized)) {
      return 'mute';
    }
    if (RegExp(
      r'^(?:pause(?:\s+(?:the\s+)?(?:music|song|track|audio|media|playback|current\s+playback))?|stop\s+(?:the\s+)?(?:music|song|track|playback)|gaana\s+roko|gaane\s+thambav|music\s+pause\s+kar\s+do|गाना\s+रोको)$',
    ).hasMatch(normalized)) {
      return 'media_pause';
    }
    if (RegExp(
      r'^(?:resume(?:\s+(?:the\s+)?(?:music|song|track|audio|media|playback))?|unpause(?:\s+(?:the\s+)?(?:music|song|track|audio|media|playback))?|continue\s+playing|gaana\s+phir\s+chalu\s+karo|gaane\s+punha\s+suru\s+kar|music\s+resume\s+kar)$',
    ).hasMatch(normalized)) {
      return 'media_resume';
    }
    if (RegExp(
      r'^(?:next\s+(?:song|track|music)|skip(?:\s+(?:this|the))?\s+(?:song|track)|skip\s+forward(?:\s+to\s+next\s+track)?|agla\s+gaana(?:\s+lagao)?|dusra\s+song\s+bajao|pudhe\s+gaane\s+lav)$',
    ).hasMatch(normalized)) {
      return 'media_next';
    }
    if (RegExp(
      r'^(?:previous\s+(?:song|track|music)|last\s+(?:song|track)|go\s+back\s+to\s+(?:the\s+)?(?:last|previous)\s+(?:song|track)|replay\s+(?:the\s+)?previous\s+(?:song|track)|pichla\s+gaana(?:\s+lagao)?|pehle\s+wala\s+song\s+bajao|magchya\s+gaane\s+lav)$',
    ).hasMatch(normalized)) {
      return 'media_prev';
    }
    if (RegExp(
      r'^(?:(?:turn|set)\s+(?:the\s+)?(?:screen\s+|display\s+)?brightness\s+up|(?:screen\s+|display\s+)?brightness\s+up|(?:increase|raise)\s+(?:the\s+)?(?:screen\s+|display\s+)?brightness|make\s+(?:the\s+)?screen\s+brighter|brighter|brightness\s+badhao|brightness\s+vadhav|roshni\s+thodi\s+tez\s+karo)$',
    ).hasMatch(normalized)) {
      return 'brightness_up';
    }
    if (RegExp(
      r'^(?:(?:turn|set)\s+(?:the\s+)?(?:screen\s+|display\s+)?brightness\s+down|(?:screen\s+|display\s+)?brightness\s+down|(?:decrease|lower|reduce)\s+(?:the\s+)?(?:screen\s+|display\s+)?brightness|dim\s+(?:the\s+)?screen|darker|brightness\s+kam\s+karo|brightness\s+kami\s+kar|screen\s+halki\s+karo)$',
    ).hasMatch(normalized)) {
      return 'brightness_down';
    }
    return null;
  }

  /// Rewrites scrambled/colloquial English, Hinglish, and Marathi sentences
  /// into canonical script commands in <1 ms (zero LLM needed).
  static String? _rewriteFlexibleIntent(String lower) {
    final tokens = lower
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toSet();
    if (tokens.isEmpty) return null;

    if (tokens.contains('battery') || tokens.contains('charge')) {
      if (tokens.any((t) => const {'kitni', 'kitna', 'check', 'status', 'level', 'percent', 'percentage', 'bachi', 'left', 'how'}.contains(t))) {
        return 'battery';
      }
    }
    if (tokens.any((t) => const {'ram', 'memory'}.contains(t)) &&
        tokens.any((t) => const {'kitna', 'kitni', 'free', 'khali', 'check', 'status', 'how', 'bacha', 'available'}.contains(t))) {
      return 'check ram';
    }
    if (tokens.any((t) => const {'storage', 'space', 'jagah'}.contains(t)) &&
        tokens.any((t) => const {'kitna', 'kitni', 'free', 'khali', 'check', 'status', 'how', 'bachi', 'left'}.contains(t))) {
      return 'check storage';
    }
    if (tokens.any((t) => const {'time', 'baje', 'clock', 'samay'}.contains(t)) &&
        tokens.any((t) => const {'what', 'tell', 'kya', 'kitne', 'hua', 'is', 'abhi', 'current'}.contains(t))) {
      return 'what time is it';
    }
    if (tokens.any((t) => const {'date', 'din', 'day', 'tarikh', 'taarikh'}.contains(t)) &&
        tokens.any((t) => const {'what', 'today', 'aaj', 'kya', 'kaun', 'is'}.contains(t))) {
      return 'what day is today';
    }
    if (tokens.any((t) => const {'brief', 'briefing', 'summary', 'routine', 'report'}.contains(t)) &&
        tokens.any((t) => const {'morning', 'daily', 'status', 'phone', 'me', 'bata', 'batao', 'give'}.contains(t))) {
      return 'morning briefing';
    }
    if (tokens.any((t) => const {'torch', 'flashlight', 'flash', 'light'}.contains(t))) {
      if (tokens.any((t) => const {'off', 'band', 'bujhao', 'close', 'stop'}.contains(t))) {
        return 'turn off flashlight';
      }
      if (tokens.any((t) => const {'on', 'jalao', 'chalu', 'start', 'open', 'lav'}.contains(t))) {
        return 'turn on flashlight';
      }
    }
    if (tokens.contains('screen') &&
        tokens.any((t) => const {'read', 'padh', 'padho', 'summarize', 'bata', 'batao', 'whats'}.contains(t))) {
      return 'read the screen';
    }
    if (tokens.any((t) => const {'wifi', 'wi-fi'}.contains(t)) &&
        tokens.any((t) => const {'open', 'khol', 'kholo', 'setting', 'settings'}.contains(t))) {
      return 'open wifi';
    }
    if (tokens.contains('bluetooth') &&
        tokens.any((t) => const {'open', 'khol', 'kholo', 'setting', 'settings'}.contains(t))) {
      return 'open bluetooth';
    }
    if (tokens.any((t) => const {'notification', 'notifications'}.contains(t)) &&
        tokens.any((t) => const {'open', 'khol', 'kholo', 'setting', 'settings'}.contains(t))) {
      return 'open notifications';
    }
    if (tokens.any((t) => const {'permission', 'permissions'}.contains(t)) &&
        tokens.any((t) => const {'open', 'khol', 'kholo', 'setting', 'settings'}.contains(t))) {
      return 'open app permissions';
    }
    if (tokens.contains('accessibility') &&
        tokens.any((t) => const {'open', 'khol', 'kholo', 'setting', 'settings'}.contains(t))) {
      return 'open accessibility settings';
    }
    // Scrambled call phrases ("dad ko phone zara lagao" / "ring please mummy").
    final callMatch = RegExp(
      r'\b(?:call|phone|dial|ring)\b\s+(?:to\s+|my\s+|zara\s+|please\s+)?([a-z0-9+][a-z0-9\s+.-]{1,30})$',
      caseSensitive: false,
    ).firstMatch(lower);
    if (callMatch != null && !lower.startsWith('call ')) {
      final who = callMatch.group(1)!.replaceAll(RegExp(r'\b(?:please|zara|karo|kar|lagao|laga|do|na)\b', caseSensitive: false), '').trim();
      if (who.isNotEmpty) return 'call $who';
    }
    // Scrambled open phrases ("yaar instagram zara open" / "can open camera").
    final openMatch = RegExp(
      r'\b(?:open|launch|kholo|khol)\b\s+(?:the\s+|app\s+|zara\s+)?([a-z0-9][a-z0-9\s]{1,28})$',
      caseSensitive: false,
    ).firstMatch(lower);
    if (openMatch != null && !lower.startsWith('open ')) {
      final app = openMatch.group(1)!.replaceAll(RegExp(r'\b(?:app|please|zara|karo|kar|do|na)\b', caseSensitive: false), '').trim();
      if (app.isNotEmpty) return 'open $app';
    }
    return null;
  }

  Future<ActionResult> confirmCall({
    required PendingCallConfirmation request,
    required ContactMatch selected,
    required ActionPrincipal principal,
    required bool userConfirmed,
    bool preferDirectCall = false,
  }) async {
    if (!userConfirmed) {
      _security.cancelCallConfirmation(principal: principal, request: request);
      await _auditWriter('call_confirmation_cancelled', {
        'principal': principal.name,
        'capability': ActionCapability.requestPhoneDialer.name,
      });
      return const ActionResult(
        message: 'Call cancelled.',
      );
    }

    late final ContactMatch authorized;
    try {
      authorized = _security.authorizeConfirmedCall(
        principal: principal,
        request: request,
        selected: selected,
        userConfirmed: true,
      );
    } on ActionSecurityException {
      await _recordDenied(principal, ActionCapability.requestPhoneDialer);
      rethrow;
    }
    final useDirect = preferDirectCall && await _directCallPermissionChecker();
    await _auditWriter('call_confirmation_accepted', {
      'principal': principal.name,
      'capability': ActionCapability.requestPhoneDialer.name,
      'directCall': useDirect,
    });
    if (useDirect) {
      await _handoff(
        principal,
        ActionCapability.requestPhoneDialer,
        () => _bridge.placeDirectCall(authorized.number),
      );
      return ActionResult(
        message: 'Calling ${authorized.name}.',
      );
    }
    await _handoff(
      principal,
      ActionCapability.requestPhoneDialer,
      () => _bridge.openDialer(authorized.number),
    );
    return ActionResult(
      message:
          'Opened the dialer for ${authorized.name}. Review the number and press Call in the Android phone app.',
    );
  }

  Future<void> cancelCall(
    PendingCallConfirmation request, {
    required ActionPrincipal principal,
  }) async {
    try {
      _security.cancelCallConfirmation(principal: principal, request: request);
    } on ActionSecurityException {
      await _recordDenied(principal, ActionCapability.requestPhoneDialer);
      rethrow;
    }
    await _auditWriter('call_confirmation_cancelled', {
      'principal': principal.name,
      'capability': ActionCapability.requestPhoneDialer.name,
    });
  }
}
