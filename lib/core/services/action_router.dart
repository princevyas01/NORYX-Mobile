import 'package:flutter/services.dart';

import '../models/noryx_state.dart';
import '../storage/noryx_database.dart';
import 'action_security_service.dart';
import 'android_bridge.dart';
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
    'youtube': 'com.google.android.youtube',
    'you tube': 'com.google.android.youtube',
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
    // Strip leading wake phrase ("Hey NORYX,", "OK Noryx", "Noryx,").
    text = text.replaceFirst(
      RegExp(r'^(?:hey|hi|hello|ok|okay)\s+(?:noryx|norix|norax|naricks|narek|nori)\s*[,.:;!?-]*\s*', caseSensitive: false),
      '',
    );
    text = text.replaceFirst(
      RegExp(r'^(?:noryx|norix|norax)\s*[,.:;!?-]+\s*', caseSensitive: false),
      '',
    );
    // Strip polite filler prefixes.
    text = text.replaceFirst(
      RegExp(r'^(?:please|kindly|can you|could you|would you|will you|just)\s+(?:please\s+)?', caseSensitive: false),
      '',
    );
    // Strip leading/trailing quotes and punctuation.
    text = text.replaceAll(RegExp(r'^[“”"\x27.,!?;:\s-]+|[“”"\x27.,!?;:\s-]+$'), '').trim();
    // Strip stray comma right after Whisper command verb ("Play, Kesariya." -> "Play Kesariya").
    text = text.replaceFirstMapped(
      RegExp(r'^(play|open|launch|start|call|phone|dial|ring)[,;:]+\s+', caseSensitive: false),
      (m) => '${m.group(1)} ',
    );
    // Normalize Hinglish "torch/flashlight jalao | band karo".
    if (RegExp(r'^(?:torch|flashlight|flash)\s+(?:jalao|chalu karo|on karo)$', caseSensitive: false).hasMatch(text)) {
      return 'turn on flashlight';
    }
    if (RegExp(r'^(?:torch|flashlight|flash)\s+(?:band karo|bujhao|off karo)$', caseSensitive: false).hasMatch(text)) {
      return 'turn off flashlight';
    }
    // Normalize Hinglish "X ko call karo" -> "call X".
    final hinglishCall = RegExp(
      r'^(.+?)\s+(?:ko|la)\s+(?:call|phone|dial)\s*(?:karo|kara|karna|laga|lagao)?$',
      caseSensitive: false,
    ).firstMatch(text);
    if (hinglishCall != null) {
      return 'call ${hinglishCall.group(1)!.trim()}';
    }
    // Normalize Hinglish "X kholo" -> "open X".
    final hinglishOpen = RegExp(
      r'^(.+?)\s+(?:kholo|khol|chalu karo|start karo)$',
      caseSensitive: false,
    ).firstMatch(text);
    if (hinglishOpen != null) {
      return 'open ${hinglishOpen.group(1)!.trim()}';
    }
    // Normalize Hinglish "X bajao / chalao / play karo" -> "play X".
    final hinglishPlay = RegExp(
      r'^(.+?)\s+(?:bajao|chalao|lagao|play karo)$',
      caseSensitive: false,
    ).firstMatch(text);
    if (hinglishPlay != null) {
      return 'play ${hinglishPlay.group(1)!.trim()}';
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
  }) async {
    final command = normalizeSpokenCommand(raw);
    if (command.isEmpty) {
      return const ActionResult(message: 'Enter a command.');
    }
    final lower = command.toLowerCase();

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
        return ActionResult(message: torchOn ? 'Flashlight turned on.' : 'Flashlight turned off.');
      } on PlatformException catch (error) {
        return ActionResult(
          message: error.message ?? 'Grant Camera permission (flashlight only) in Permissions first.',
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
          return const ActionResult(message: 'Opened SpinWave music player.');
        }
        if (mode == 'intent_sent') {
          return ActionResult(message: 'Sent "$query" to SpinWave music player.');
        }
        return ActionResult(
          message:
              'Opened SpinWave for "$query". Note: SpinWave needs its play-search intent receiver added to auto-start a specific song.',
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
      if (package == null) {
        return ActionResult(
          message:
              'App "$target" is not in the current safe launch allowlist.',
        );
      }

      await _authorize(principal, ActionCapability.launchAllowlistedApp);
      if (package == 'android.settings.SETTINGS') {
        await _handoff(
          principal,
          ActionCapability.launchAllowlistedApp,
          () => _bridge.openSettings('general'),
        );
      } else {
        await _handoff(
          principal,
          ActionCapability.launchAllowlistedApp,
          () => _bridge.launchApp(package),
        );
      }
      return ActionResult(message: 'Opened $target.');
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
        lower.contains('check my battery')) {
      await _authorize(principal, ActionCapability.readDeviceDiagnostics);
      final device = await _perform(
        principal,
        ActionCapability.readDeviceDiagnostics,
        _bridge.getDeviceInfo,
      );
      final battery = device.batteryPercent < 0
          ? 'Battery percentage unavailable'
          : 'Battery: ${device.batteryPercent}%';
      return ActionResult(
        message: '$battery. Device: ${device.manufacturer} ${device.model}.',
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
        final promptMessage = confirmation.contacts.length == 1
            ? (canDirect
                ? 'Call ${target.name} now? Say yes to confirm or no to cancel.'
                : 'Ready to call ${target.name}. Say yes to confirm or tap to continue.')
            : 'I found ${confirmation.contacts.length} matches for $query. Choose one to confirm.';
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

    return const ActionResult(
      handled: false,
      message:
          'No deterministic local phone action matched that command. Load a compatible GGUF model for private reasoning, or explicitly choose Gemini and review its per-task consent dialog.',
    );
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
        message: 'Calling ${authorized.name} now.',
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
