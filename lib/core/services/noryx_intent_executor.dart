import 'package:flutter/services.dart';

import '../models/noryx_model_response.dart';
import '../models/noryx_state.dart';
import '../storage/noryx_database.dart';
import 'action_router.dart';
import 'action_security_service.dart';
import 'android_bridge.dart';
import 'gemini_service.dart';
import 'owner_voice_service.dart';
import 'reminder_service.dart';
import 'runtime_journal.dart';

/// Structured outcome of executing a parsed [NoryxModelResponse] or
/// [NoryxAgentStep] through NORYX's real local services and safety gates.
class NoryxExecutionResult {
  const NoryxExecutionResult({
    required this.reply,
    required this.intentOrAction,
    this.handled = true,
    this.requiresConfirmation = false,
    this.requiresCallConfirmation = false,
    this.isRefused = false,
    this.callConfirmation,
    this.contacts = const [],
    this.directCallEligible = false,
    this.data,
  });

  /// Clean, human-facing reply safe for chat display and offline TTS.
  final String reply;

  /// Canonical intent name (27 router intents) or agent action (8 actions).
  final String intentOrAction;

  final bool handled;
  final bool requiresConfirmation;
  final bool requiresCallConfirmation;
  final bool isRefused;
  final PendingCallConfirmation? callConfirmation;
  final List<ContactMatch> contacts;
  final bool directCallEligible;
  final Object? data;
}

/// Safe dispatcher connecting finetuned NORYX router JSON (27 intents) and
/// Accessibility UI-agent JSON (8 actions) to real local NORYX services.
///
/// SECURITY INVARIANTS:
/// - Never trusts `needs_confirmation: false` from model output.
/// - Always forces confirmation/blocking for `call_contact`, `draft_message`,
///   `delete_note`, `gemini_explicit`, mutating `email_action`, destructive
///   `memory_manage`, and any UI-agent step targeting Call/Send/Pay/Order/Book/
///   Transfer/Post/Delete/Allow/Install or password/OTP fields.
/// - Never invokes `GeminiService.generate` silently.
/// - Treats `owner_voice` strictly as personalization (`mayAuthorizeAction == false`).
/// - Routes existing device commands through [ActionRouter] so audit journaling
///   and [ActionSecurityService] apply uniformly.
class NoryxIntentExecutor {
  NoryxIntentExecutor({
    ActionRouter? router,
    AndroidBridge? bridge,
    ActionSecurityService? security,
    this._reminderService,
    ActionAuditWriter? auditWriter,
    Future<bool> Function()? hasOwnerVoiceProfile,
    this._reminderLister,
    this._reminderCreator,
    this._memorySearcher,
    this._memorySaver,
    this._noteSearcher,
    bool Function()? privacyLockChecker,
    DateTime Function()? clock,
  })  : _bridge = bridge ?? AndroidBridge(),
        _router = router ?? ActionRouter(bridge: bridge ?? AndroidBridge()),
        _security = security ?? ActionSecurityService(),
        _auditWriter = auditWriter ?? RuntimeJournal.instance.recordRequired,
        _hasOwnerVoiceProfile =
            hasOwnerVoiceProfile ?? OwnerVoiceService.instance.hasEnrolledProfile,
        _privacyLockChecker =
            privacyLockChecker ?? (() => GeminiService.isPrivacyShutdownActive),
        _clock = clock ?? DateTime.now;

  final AndroidBridge _bridge;
  final ActionRouter _router;
  final ActionSecurityService _security;
  final ReminderService? _reminderService;
  final ActionAuditWriter _auditWriter;
  final Future<bool> Function() _hasOwnerVoiceProfile;
  final Future<List<Map<String, Object?>>> Function()? _reminderLister;
  final Future<String> Function({
    required String title,
    required String body,
    required DateTime fireAt,
  })? _reminderCreator;
  final Future<List<Map<String, Object?>>> Function(String query)? _memorySearcher;
  final Future<int> Function({required String key, required String value})? _memorySaver;
  final Future<List<Map<String, Object?>>> Function(String query)? _noteSearcher;
  final bool Function() _privacyLockChecker;
  final DateTime Function() _clock;

  static const Set<String> _kSupportedDeviceControls = <String>{
    'volume_up',
    'volume_down',
    'mute',
    'media_pause',
    'media_resume',
    'media_next',
    'media_prev',
    'brightness_up',
    'brightness_down',
  };

  /// Dispatches a parsed router response across all 27 canonical intents.
  Future<NoryxExecutionResult> executeResponse(
    NoryxModelResponse response, {
    ActionPrincipal principal = ActionPrincipal.interactiveUi,
  }) async {
    final intent = response.intent;
    final slots = response.slots;
    final modelReply = sanitizeSpokenReply(response.reply);

    // Non-structured fallback (stock GGUF or safe broken-JSON recovery): never
    // trigger side effects.
    if (!response.isStructured) {
      return NoryxExecutionResult(
        reply: modelReply.isNotEmpty
            ? modelReply
            : 'I could not process that request cleanly. Please try again.',
        intentOrAction: 'chat_local',
        handled: true,
      );
    }

    switch (intent) {
      case 'refuse_unsafe':
        return NoryxExecutionResult(
          reply: modelReply.isNotEmpty
              ? modelReply
              : 'I cannot perform that request for safety and privacy reasons.',
          intentOrAction: intent,
          handled: true,
          isRefused: true,
        );

      case 'chat_local':
        return NoryxExecutionResult(
          reply: modelReply.isNotEmpty ? modelReply : 'Okay.',
          intentOrAction: intent,
          handled: true,
        );

      case 'open_app':
        final appName = (slots['app_name'] ?? '').trim();
        if (appName.isEmpty) {
          return NoryxExecutionResult(
            reply: modelReply.isNotEmpty ? modelReply : 'Which app would you like me to open?',
            intentOrAction: intent,
          );
        }
        return _fromActionResult(
          intent,
          await _router.execute('open $appName', principal: principal),
        );

      case 'play_music':
        final songQuery = (slots['song_query'] ?? '').trim();
        final command = songQuery.isEmpty ? 'open spinwave' : 'play $songQuery';
        return _fromActionResult(
          intent,
          await _router.execute(command, principal: principal),
        );

      case 'call_contact':
        // HARD SECURITY: never dial directly; always issue explicit confirmation.
        final contactName = (slots['contact_name'] ?? '').trim();
        if (contactName.isEmpty) {
          return const NoryxExecutionResult(
            reply: 'Who would you like to call? Please say the contact name.',
            intentOrAction: 'call_contact',
            requiresConfirmation: true,
          );
        }
        final routed = await _router.execute('call $contactName', principal: principal);
        return NoryxExecutionResult(
          reply: sanitizeSpokenReply(routed.message).isNotEmpty
              ? sanitizeSpokenReply(routed.message)
              : 'Ready to call $contactName. Say yes or no to confirm.',
          intentOrAction: intent,
          handled: routed.handled,
          requiresConfirmation: true,
          requiresCallConfirmation: routed.requiresCallConfirmation,
          callConfirmation: routed.callConfirmation,
          contacts: routed.contacts,
          directCallEligible: routed.directCallEligible,
          data: routed.data,
        );

      case 'draft_message':
        // HARD SECURITY: never send SMS/WhatsApp automatically.
        final app = (slots['app_name'] ?? 'Messages').trim();
        final recipient = (slots['recipient'] ?? '').trim();
        final body = (slots['message_text'] ?? '').trim();
        final targetDesc = recipient.isEmpty ? 'your contact' : recipient;
        final textDesc = body.isEmpty ? '' : ' saying "$body"';
        return NoryxExecutionResult(
          reply:
              'Draft ready for $targetDesc on $app$textDesc. NORYX will not send messages automatically — please review and confirm before sending.',
          intentOrAction: intent,
          requiresConfirmation: true,
        );

      case 'create_note':
        final noteBody = (slots['note_body'] ?? '').trim();
        if (noteBody.isEmpty) {
          return NoryxExecutionResult(
            reply: modelReply.isNotEmpty
                ? modelReply
                : 'Open Notes to create a draft, or tell me what to write.',
            intentOrAction: intent,
          );
        }
        return _fromActionResult(
          intent,
          await _router.execute('create a note $noteBody', principal: principal),
        );

      case 'search_notes':
        final query = (slots['note_query'] ?? '').trim();
        final cmd = query.isEmpty ? 'find my notes' : 'find my notes $query';
        return _fromActionResult(
          intent,
          await _router.execute(cmd, principal: principal),
        );

      case 'delete_note':
        // HARD SECURITY: never delete notes automatically.
        final query = (slots['note_query'] ?? '').trim();
        var matchInfo = '';
        if (query.isNotEmpty) {
          try {
            final rows = _noteSearcher != null
                ? await _noteSearcher(query)
                : (NoryxDatabase.instance.isOpen
                    ? await NoryxDatabase.instance.searchNotes(query)
                    : const <Map<String, Object?>>[]);
            if (rows.isNotEmpty) {
              matchInfo = ' Found ${rows.length} matching note${rows.length == 1 ? '' : 's'}.';
            }
          } catch (_) {
            // Read-only lookup failure must never bypass confirmation gate.
          }
        }
        final subject = query.isEmpty ? 'a note' : '"$query"';
        return NoryxExecutionResult(
          reply:
              'I will not delete $subject automatically.$matchInfo Please open Notes to review and confirm deletion.',
          intentOrAction: intent,
          requiresConfirmation: true,
        );

      case 'set_reminder':
        return _handleSetReminder(slots, modelReply, principal: principal);

      case 'list_reminders':
        return _handleListReminders(principal: principal);

      case 'search_documents':
        final docQuery = (slots['doc_query'] ?? '').trim();
        final suffix = docQuery.isEmpty ? '' : ' for "$docQuery"';
        return NoryxExecutionResult(
          reply:
              'Open Documents inside NORYX to search your local granted files$suffix. Nothing is uploaded to the cloud.',
          intentOrAction: intent,
        );

      case 'memory_manage':
        return _handleMemoryManage(response, principal: principal);

      case 'email_action':
        return _handleEmailAction(response, principal: principal);

      case 'gemini_explicit':
        // HARD SECURITY: never call Gemini silently; honor privacy shutdown lock.
        if (_privacyLockChecker()) {
          return const NoryxExecutionResult(
            reply:
                'Gemini is completely shut down while continuous listening, calling, or app actions are active. Stop Hey NORYX listening first, then tap Ask Gemini to approve a text-only request.',
            intentOrAction: 'gemini_explicit',
            requiresConfirmation: true,
            isRefused: true,
          );
        }
        final query = (slots['query'] ?? '').trim();
        final queryHint = query.isEmpty ? '' : ' for "$query"';
        return NoryxExecutionResult(
          reply:
              'I never send data to Gemini automatically. Tap Ask Gemini$queryHint to review the exact text and grant one-time consent.',
          intentOrAction: intent,
          requiresConfirmation: true,
        );

      case 'owner_voice':
        // HARD SECURITY: personalization only — NEVER security authentication.
        var enrolled = false;
        try {
          enrolled = await _hasOwnerVoiceProfile();
        } catch (_) {
          enrolled = false;
        }
        final action = (slots['action'] ?? '').trim().toLowerCase();
        final statusText = enrolled
            ? 'An owner voice profile is enrolled.'
            : 'No owner voice profile is enrolled yet.';
        final guidance = action.contains('enroll') || action.contains('train') || action.contains('add')
            ? ' Open Security Centre to enroll your voice.'
            : action.contains('delete') || action.contains('remove')
                ? ' Open Security Centre to manage or remove your voice profile.'
                : '';
        return NoryxExecutionResult(
          reply:
              '$statusText$guidance Voice matching is for personalization only and never authorizes calls, payments, or deletions.',
          intentOrAction: intent,
        );

      case 'flashlight':
        final state = (slots['state'] ?? '').trim().toLowerCase();
        if (const {'on', 'enable', 'enabled', 'true', '1', 'jalao', 'chalu', 'lav'}
            .contains(state)) {
          return _fromActionResult(
            intent,
            await _router.execute('turn on flashlight', principal: principal),
          );
        }
        if (const {'off', 'disable', 'disabled', 'false', '0', 'band', 'bujhao'}
            .contains(state)) {
          return _fromActionResult(
            intent,
            await _router.execute('turn off flashlight', principal: principal),
          );
        }
        return NoryxExecutionResult(
          reply: modelReply.isNotEmpty
              ? modelReply
              : 'Would you like to turn the flashlight on or off?',
          intentOrAction: intent,
        );

      case 'device_control':
        return _handleDeviceControl(slots, modelReply, principal: principal);

      case 'open_settings':
        return _handleOpenSettings(slots, modelReply, principal: principal);

      case 'device_battery':
        return _fromActionResult(
          intent,
          await _router.execute('battery', principal: principal),
        );

      case 'device_ram':
        return _fromActionResult(
          intent,
          await _router.execute('check ram', principal: principal),
        );

      case 'device_storage':
        return _fromActionResult(
          intent,
          await _router.execute('check storage', principal: principal),
        );

      case 'morning_briefing':
        return _fromActionResult(
          intent,
          await _router.execute('morning briefing', principal: principal),
        );

      case 'sleep_mode':
        return _fromActionResult(
          intent,
          await _router.execute('sleep mode', principal: principal),
        );

      case 'get_time':
        return _fromActionResult(
          intent,
          await _router.execute('what time is it', principal: principal),
        );

      case 'get_date':
        return _fromActionResult(
          intent,
          await _router.execute('what day is today', principal: principal),
        );

      case 'read_screen':
        return _fromActionResult(
          intent,
          await _router.execute('read the screen', principal: principal),
        );

      default:
        return NoryxExecutionResult(
          reply: modelReply.isNotEmpty
              ? modelReply
              : 'I could not handle that request locally.',
          intentOrAction: 'chat_local',
          handled: true,
        );
    }
  }

  /// Dispatches a single Accessibility UI-agent step safely.
  ///
  /// Re-checks sensitive target patterns against both `step.args` and the live
  /// [screenTree] before delegating to [AndroidBridge.performUiAction].
  Future<NoryxExecutionResult> executeAgentStep(
    NoryxAgentStep step, {
    String? screenTree,
    ActionPrincipal principal = ActionPrincipal.interactiveUi,
  }) async {
    final cleanReply = sanitizeSpokenReply(step.reply);

    if (step.action == 'refuse_unsafe') {
      return NoryxExecutionResult(
        reply: cleanReply.isNotEmpty
            ? cleanReply
            : 'I stopped safely for your security.',
        intentOrAction: 'refuse_unsafe',
        isRefused: true,
      );
    }

    if (step.action == 'ask_confirmation') {
      return NoryxExecutionResult(
        reply: cleanReply.isNotEmpty
            ? cleanReply
            : 'Please confirm this action manually before I continue.',
        intentOrAction: 'ask_confirmation',
        requiresConfirmation: true,
      );
    }

    if (step.action == 'done') {
      return NoryxExecutionResult(
        reply: cleanReply.isNotEmpty ? cleanReply : 'Done.',
        intentOrAction: 'done',
      );
    }

    // Fail closed if non-UI principal tries to drive device/screen actions.
    try {
      _security.requireAllowed(
        principal: principal,
        capability: step.action == 'open_app'
            ? ActionCapability.launchAllowlistedApp
            : ActionCapability.readAccessibleScreen,
      );
    } on ActionSecurityException catch (error) {
      return NoryxExecutionResult(
        reply: error.message,
        intentOrAction: step.action,
        isRefused: true,
      );
    }

    if (step.action == 'open_app') {
      final appName = step.appName;
      if (appName == null || appName.isEmpty) {
        return const NoryxExecutionResult(
          reply: 'No app name was specified.',
          intentOrAction: 'open_app',
        );
      }
      return _fromActionResult(
        'open_app',
        await _router.execute('open $appName', principal: principal),
      );
    }

    // Defense-in-depth sensitivity re-check on the current screen tree.
    final sensitiveReason = step.requiresForcedConfirmation
        ? (step.sensitiveMatchReason ?? 'sensitive_action')
        : NoryxAgentStep.detectSensitiveAgentAction(
            action: step.action,
            args: step.args,
            screenTree: screenTree,
          );
    if (sensitiveReason != null) {
      final isSecretInput = sensitiveReason == 'password_or_secret_field';
      return NoryxExecutionResult(
        reply: isSecretInput
            ? 'I will not type into a password or OTP field.'
            : 'This screen button looks sensitive ($sensitiveReason). Please tap it yourself to confirm.',
        intentOrAction: step.action,
        requiresConfirmation: !isSecretInput,
        isRefused: isSecretInput,
      );
    }

    return GeminiService.runWithPrivacyLock(() async {
      await _auditWriter('ui_agent_action_authorized', {
        'principal': principal.name,
        'action': step.action,
      });
      try {
        switch (step.action) {
          case 'ui_tap':
            final nodeId = step.nodeId;
            if (nodeId == null) {
              return const NoryxExecutionResult(
                reply: 'No target element ID was provided.',
                intentOrAction: 'ui_tap',
              );
            }
            final status = await _bridge.performUiAction(
              action: 'tap',
              nodeId: nodeId,
            );
            return NoryxExecutionResult(
              reply: status == 'ok'
                  ? (cleanReply.isNotEmpty ? cleanReply : 'Tapped.')
                  : 'Could not tap that item: $status',
              intentOrAction: 'ui_tap',
            );

          case 'ui_type':
            final nodeId = step.nodeId;
            final text = step.text;
            if (nodeId == null || text == null || text.isEmpty) {
              return const NoryxExecutionResult(
                reply: 'No input target or text was provided.',
                intentOrAction: 'ui_type',
              );
            }
            final status = await _bridge.performUiAction(
              action: 'type',
              nodeId: nodeId,
              text: text,
            );
            return NoryxExecutionResult(
              reply: status == 'ok'
                  ? (cleanReply.isNotEmpty ? cleanReply : 'Entered text.')
                  : 'Could not type into that field: $status',
              intentOrAction: 'ui_type',
            );

          case 'ui_scroll':
            final status = await _bridge.performUiAction(
              action: 'scroll',
              direction: step.direction,
            );
            return NoryxExecutionResult(
              reply: status == 'ok'
                  ? (cleanReply.isNotEmpty ? cleanReply : 'Scrolling ${step.direction}.')
                  : 'Could not scroll: $status',
              intentOrAction: 'ui_scroll',
            );

          case 'ui_back':
            final status = await _bridge.performUiAction(action: 'back');
            return NoryxExecutionResult(
              reply: status == 'ok'
                  ? (cleanReply.isNotEmpty ? cleanReply : 'Going back.')
                  : 'Could not go back: $status',
              intentOrAction: 'ui_back',
            );

          default:
            return const NoryxExecutionResult(
              reply: 'I stopped safely because that screen action is not supported.',
              intentOrAction: 'refuse_unsafe',
              isRefused: true,
            );
        }
      } on PlatformException catch (error) {
        if (error.code == 'CONFIRMATION_REQUIRED') {
          return NoryxExecutionResult(
            reply:
                'Android Accessibility blocked that tap until you confirm it manually on screen.',
            intentOrAction: step.action,
            requiresConfirmation: true,
          );
        }
        if (error.code == 'SENSITIVE_INPUT_BLOCKED') {
          return NoryxExecutionResult(
            reply: 'I will not type into a password, OTP, or card field.',
            intentOrAction: step.action,
            isRefused: true,
          );
        }
        if (error.code == 'ACCESSIBILITY_DISABLED') {
          return NoryxExecutionResult(
            reply: 'Enable NORYX Accessibility in Android Settings first.',
            intentOrAction: step.action,
          );
        }
        return NoryxExecutionResult(
          reply: error.message?.trim().isNotEmpty == true
              ? error.message!.trim()
              : 'Screen action failed.',
          intentOrAction: step.action,
        );
      }
    });
  }

  Future<NoryxExecutionResult> _handleSetReminder(
    Map<String, String> slots,
    String modelReply, {
    required ActionPrincipal principal,
  }) async {
    if (principal != ActionPrincipal.interactiveUi) {
      return NoryxExecutionResult(
        reply: 'Action denied: ${principal.name} cannot schedule reminders.',
        intentOrAction: 'set_reminder',
        isRefused: true,
      );
    }
    final reminderText = (slots['reminder_text'] ?? '').trim();
    final whenText = (slots['when_text'] ?? '').trim();
    if (reminderText.isEmpty) {
      return NoryxExecutionResult(
        reply: modelReply.isNotEmpty
            ? modelReply
            : 'Open Reminders to set a reminder, or tell me what to remind you about and when.',
        intentOrAction: 'set_reminder',
      );
    }
    final fireAt = parseSimpleReminderTime(whenText, _clock());
    if (fireAt == null) {
      final timeHint = whenText.isEmpty ? '' : ' for "$whenText"';
      return NoryxExecutionResult(
        reply:
            'Open Reminders to pick the exact time$timeHint for "$reminderText".',
        intentOrAction: 'set_reminder',
      );
    }
    final canCreate = _reminderCreator != null ||
        _reminderService != null ||
        NoryxDatabase.instance.isOpen;
    if (!canCreate) {
      return NoryxExecutionResult(
        reply:
            'Open Reminders inside NORYX to save "$reminderText".',
        intentOrAction: 'set_reminder',
      );
    }
    try {
      await _auditWriter('local_reminder_authorized', {
        'principal': principal.name,
      });
      if (_reminderCreator != null) {
        await _reminderCreator(
          title: reminderText,
          body: reminderText,
          fireAt: fireAt,
        );
      } else {
        final service = _reminderService ?? ReminderService(bridge: _bridge);
        await service.create(
          title: reminderText,
          body: reminderText,
          fireAt: fireAt,
        );
      }
      final hh = fireAt.hour == 0 ? 12 : (fireAt.hour > 12 ? fireAt.hour - 12 : fireAt.hour);
      final mm = fireAt.minute.toString().padLeft(2, '0');
      final period = fireAt.hour >= 12 ? 'PM' : 'AM';
      return NoryxExecutionResult(
        reply: 'Reminder set for $hh:$mm $period: $reminderText.',
        intentOrAction: 'set_reminder',
      );
    } catch (error) {
      return NoryxExecutionResult(
        reply: 'Could not schedule reminder: $error',
        intentOrAction: 'set_reminder',
      );
    }
  }

  Future<NoryxExecutionResult> _handleListReminders({
    required ActionPrincipal principal,
  }) async {
    if (principal != ActionPrincipal.interactiveUi) {
      return NoryxExecutionResult(
        reply: 'Action denied: ${principal.name} cannot read reminders.',
        intentOrAction: 'list_reminders',
        isRefused: true,
      );
    }
    final hasSource = _reminderLister != null ||
        _reminderService != null ||
        NoryxDatabase.instance.isOpen;
    if (!hasSource) {
      return const NoryxExecutionResult(
        reply: 'Open Reminders inside NORYX to view your scheduled reminders.',
        intentOrAction: 'list_reminders',
      );
    }
    try {
      final rows = _reminderLister != null
          ? await _reminderLister()
          : await (_reminderService ?? ReminderService(bridge: _bridge)).list();
      final scheduled = rows.where((r) => '${r['status'] ?? ''}' == 'scheduled').toList();
      if (scheduled.isEmpty) {
        return const NoryxExecutionResult(
          reply: 'You have no upcoming reminders.',
          intentOrAction: 'list_reminders',
        );
      }
      final names = scheduled
          .take(5)
          .map((r) => '${r['title'] ?? 'Reminder'}'.trim())
          .where((s) => s.isNotEmpty)
          .join(', ');
      return NoryxExecutionResult(
        reply:
            'You have ${scheduled.length} upcoming reminder${scheduled.length == 1 ? '' : 's'}: $names.',
        intentOrAction: 'list_reminders',
      );
    } catch (_) {
      return const NoryxExecutionResult(
        reply: 'Open Reminders inside NORYX to view your scheduled reminders.',
        intentOrAction: 'list_reminders',
      );
    }
  }

  Future<NoryxExecutionResult> _handleMemoryManage(
    NoryxModelResponse response, {
    required ActionPrincipal principal,
  }) async {
    final action = (response.slots['action'] ?? '').trim().toLowerCase();
    final content = (response.slots['content'] ?? '').trim();

    if (response.requiresForcedConfirmation) {
      return const NoryxExecutionResult(
        reply:
            'I will not delete or clear saved memories automatically. Open Local Memory in More to confirm deletion.',
        intentOrAction: 'memory_manage',
        requiresConfirmation: true,
      );
    }

    if (principal != ActionPrincipal.interactiveUi) {
      return NoryxExecutionResult(
        reply: 'Action denied: ${principal.name} cannot access local memory.',
        intentOrAction: 'memory_manage',
        isRefused: true,
      );
    }

    if (const {'save', 'add', 'remember', 'store', 'create'}.contains(action) &&
        content.isNotEmpty) {
      final canSave = _memorySaver != null || NoryxDatabase.instance.isOpen;
      if (canSave) {
        try {
          await _auditWriter('local_memory_saved', {'principal': principal.name});
          final key = content.length <= 36 ? content : '${content.substring(0, 33)}…';
          if (_memorySaver != null) {
            await _memorySaver(key: key, value: content);
          } else {
            await NoryxDatabase.instance.saveMemory(key: key, value: content);
          }
          return const NoryxExecutionResult(
            reply: 'Saved locally in your private Memory. No cloud request was made.',
            intentOrAction: 'memory_manage',
          );
        } catch (error) {
          return NoryxExecutionResult(
            reply: 'Could not save to local memory: $error',
            intentOrAction: 'memory_manage',
          );
        }
      }
    }

    if (const {'list', 'show', 'search', 'recall', 'get', 'find'}.contains(action) ||
        action.isEmpty) {
      final canRead = _memorySearcher != null || NoryxDatabase.instance.isOpen;
      if (canRead) {
        try {
          final rows = _memorySearcher != null
              ? await _memorySearcher(content)
              : await NoryxDatabase.instance.searchMemories(content);
          if (rows.isEmpty) {
            return const NoryxExecutionResult(
              reply: 'No matching local memories found.',
              intentOrAction: 'memory_manage',
            );
          }
          final summary = rows
              .take(5)
              .map((r) => '${r['value'] ?? r['key'] ?? ''}'.trim())
              .where((s) => s.isNotEmpty)
              .join('; ');
          return NoryxExecutionResult(
            reply: 'Found ${rows.length} local memor${rows.length == 1 ? 'y' : 'ies'}: $summary.',
            intentOrAction: 'memory_manage',
          );
        } catch (_) {}
      }
    }

    return const NoryxExecutionResult(
      reply: 'Open Local Memory inside NORYX to view or edit saved facts.',
      intentOrAction: 'memory_manage',
    );
  }

  Future<NoryxExecutionResult> _handleEmailAction(
    NoryxModelResponse response, {
    required ActionPrincipal principal,
  }) async {
    final action = (response.slots['action'] ?? '').trim().toLowerCase();
    final query = (response.slots['query'] ?? '').trim();

    if (response.requiresForcedConfirmation) {
      return const NoryxExecutionResult(
        reply:
            'NORYX will not send, reply, forward, or delete emails automatically. Please open Gmail to review and confirm.',
        intentOrAction: 'email_action',
        requiresConfirmation: true,
      );
    }

    if (const {'open', 'inbox', 'list', 'read', 'search', 'check', 'view'}.contains(action)) {
      final routed = await _router.execute('open gmail', principal: principal);
      final qHint = query.isEmpty ? '' : ' Search for "$query" inside Gmail.';
      return NoryxExecutionResult(
        reply: '${sanitizeSpokenReply(routed.message)}$qHint No emails were read or uploaded in the background.',
        intentOrAction: 'email_action',
        handled: routed.handled,
      );
    }

    return const NoryxExecutionResult(
      reply:
          'Open Gmail inside NORYX or on your phone to check your inbox. NORYX never sends or reads emails silently.',
      intentOrAction: 'email_action',
    );
  }

  Future<NoryxExecutionResult> _handleDeviceControl(
    Map<String, String> slots,
    String modelReply, {
    required ActionPrincipal principal,
  }) async {
    final control = normalizeDeviceControl(slots['control'] ?? '');
    if (control == null) {
      return NoryxExecutionResult(
        reply: modelReply.isNotEmpty
            ? modelReply
            : 'I can adjust volume, mute, pause or resume music, skip tracks, or open brightness settings.',
        intentOrAction: 'device_control',
      );
    }

    try {
      _security.requireAllowed(
        principal: principal,
        capability: ActionCapability.openAndroidSettings,
      );
    } on ActionSecurityException catch (error) {
      return NoryxExecutionResult(
        reply: error.message,
        intentOrAction: 'device_control',
        isRefused: true,
      );
    }

    return GeminiService.runWithPrivacyLock(() async {
      await _auditWriter('action_authorized', {
        'principal': principal.name,
        'capability': ActionCapability.openAndroidSettings.name,
        'control': control,
      });
      try {
        final msg = await _bridge.deviceControl(control);
        final clean = sanitizeSpokenReply(msg);
        return NoryxExecutionResult(
          reply: clean.isNotEmpty ? clean : (modelReply.isNotEmpty ? modelReply : 'Done.'),
          intentOrAction: 'device_control',
        );
      } on PlatformException catch (error) {
        return NoryxExecutionResult(
          reply: error.message?.trim().isNotEmpty == true
              ? error.message!.trim()
              : 'Could not adjust that device setting.',
          intentOrAction: 'device_control',
        );
      }
    });
  }

  Future<NoryxExecutionResult> _handleOpenSettings(
    Map<String, String> slots,
    String modelReply, {
    required ActionPrincipal principal,
  }) async {
    final raw = (slots['setting'] ?? 'general').trim().toLowerCase();
    const routerKeys = <String, String>{
      'wifi': 'wifi',
      'wi-fi': 'wifi',
      'wireless': 'wifi',
      'bluetooth': 'bluetooth',
      'bt': 'bluetooth',
      'notifications': 'notifications',
      'notification': 'notifications',
      'permissions': 'app permissions',
      'app_permissions': 'app permissions',
      'app permissions': 'app permissions',
      'accessibility': 'accessibility settings',
      'accessibility_settings': 'accessibility settings',
    };
    final mappedRouterKey = routerKeys[raw];
    if (mappedRouterKey != null) {
      return _fromActionResult(
        'open_settings',
        await _router.execute('open $mappedRouterKey', principal: principal),
      );
    }

    try {
      _security.requireAllowed(
        principal: principal,
        capability: ActionCapability.openAndroidSettings,
      );
    } on ActionSecurityException catch (error) {
      return NoryxExecutionResult(
        reply: error.message,
        intentOrAction: 'open_settings',
        isRefused: true,
      );
    }

    return GeminiService.runWithPrivacyLock(() async {
      await _auditWriter('action_authorized', {
        'principal': principal.name,
        'capability': ActionCapability.openAndroidSettings.name,
      });
      if (raw == 'battery') {
        await _bridge.openBatterySettings();
        return const NoryxExecutionResult(
          reply: 'Opened battery settings.',
          intentOrAction: 'open_settings',
        );
      }
      final section = raw.isEmpty ? 'general' : raw;
      await _bridge.openSettings(section);
      return NoryxExecutionResult(
        reply: modelReply.isNotEmpty ? modelReply : 'Opened $section settings.',
        intentOrAction: 'open_settings',
      );
    });
  }

  NoryxExecutionResult _fromActionResult(String intent, ActionResult result) {
    final clean = sanitizeSpokenReply(result.message);
    return NoryxExecutionResult(
      reply: clean.isNotEmpty ? clean : 'Done.',
      intentOrAction: intent,
      handled: result.handled,
      requiresConfirmation: result.requiresCallConfirmation,
      requiresCallConfirmation: result.requiresCallConfirmation,
      callConfirmation: result.callConfirmation,
      contacts: result.contacts,
      directCallEligible: result.directCallEligible,
      data: result.data,
    );
  }

  /// Normalizes natural control aliases to `@android-agent`'s exact 9 keys.
  static String? normalizeDeviceControl(String raw) {
    final s = raw.trim().toLowerCase().replaceAll(RegExp(r'[\s-]+'), '_');
    if (_kSupportedDeviceControls.contains(s)) return s;
    if (s.contains('volume') && (s.contains('up') || s.contains('raise') || s.contains('increase') || s.contains('high') || s.contains('badhao') || s.contains('loud'))) {
      return 'volume_up';
    }
    if (s.contains('volume') && (s.contains('down') || s.contains('lower') || s.contains('decrease') || s.contains('low') || s.contains('kam') || s.contains('quiet'))) {
      return 'volume_down';
    }
    if (s == 'louder' || s == 'vol_up' || s == 'awaaz_badhao') return 'volume_up';
    if (s == 'quieter' || s == 'softer' || s == 'vol_down' || s == 'awaaz_kam') return 'volume_down';
    if (s.contains('mute') || s.contains('silent') || s.contains('silence')) return 'mute';
    if (s.contains('pause') || s == 'stop_music' || s == 'music_stop') return 'media_pause';
    if (s.contains('resume') || s.contains('unpause') || s.contains('continue')) return 'media_resume';
    if (s.contains('next') || s.contains('skip') || s.contains('agla')) return 'media_next';
    if (s.contains('prev') || s.contains('back_track') || s.contains('pichla')) return 'media_prev';
    if (s.contains('brightness') && (s.contains('up') || s.contains('increase') || s.contains('high') || s.contains('bright') || s.contains('badhao'))) {
      return 'brightness_up';
    }
    if (s.contains('brightness') && (s.contains('down') || s.contains('decrease') || s.contains('low') || s.contains('dim') || s.contains('kam'))) {
      return 'brightness_down';
    }
    if (s == 'brighter') return 'brightness_up';
    if (s == 'dimmer') return 'brightness_down';
    return null;
  }

  /// Parses strictly unambiguous reminder time strings (`in 10 minutes`,
  /// `in 2 hours`, `at 6:30 pm`, `tomorrow at 9 am`). Returns null when
  /// ambiguous so NORYX asks the user to confirm in Reminders instead of guessing.
  static DateTime? parseSimpleReminderTime(String raw, DateTime now) {
    final s = raw.trim().toLowerCase();
    if (s.isEmpty) return null;

    final rel = RegExp(r'^in\s+(\d{1,3})\s*(min|mins|minute|minutes|hr|hrs|hour|hours)$').firstMatch(s);
    if (rel != null) {
      final n = int.tryParse(rel.group(1)!);
      if (n == null || n <= 0) return null;
      final unit = rel.group(2)!;
      return unit.startsWith('h')
          ? now.add(Duration(hours: n))
          : now.add(Duration(minutes: n));
    }

    final clock = RegExp(r'^(?:(tomorrow)\s+)?(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)$').firstMatch(s);
    if (clock != null) {
      final isTomorrow = clock.group(1) != null;
      var hour = int.tryParse(clock.group(2)!);
      final minute = int.tryParse(clock.group(3) ?? '0');
      final period = clock.group(4)!;
      if (hour == null || minute == null || hour < 1 || hour > 12 || minute > 59) {
        return null;
      }
      if (period == 'pm' && hour != 12) hour += 12;
      if (period == 'am' && hour == 12) hour = 0;
      var candidate = DateTime(now.year, now.month, now.day, hour, minute);
      if (isTomorrow || !candidate.isAfter(now)) {
        candidate = candidate.add(const Duration(days: 1));
      }
      return candidate;
    }

    return null;
  }
}
