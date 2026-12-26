import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/models/noryx_state.dart';
import 'package:noryx_mobile/core/services/action_router.dart';
import 'package:noryx_mobile/core/services/action_security_service.dart';
import 'package:noryx_mobile/core/services/android_bridge.dart';
import 'package:noryx_mobile/core/storage/noryx_database.dart';

void main() {
  group('ActionRouter security integration', () {
    late _FakeAndroidBridge bridge;
    late ActionRouter router;
    late List<Map<String, Object?>> auditEvents;

    setUp(() {
      bridge = _FakeAndroidBridge();
      auditEvents = [];
      router = ActionRouter(
        bridge: bridge,
        auditWriter: (event, details) async {
          auditEvents.add({'event': event, ...details});
        },
      );
    });

    test('call resolution never opens the dialer before confirmation', () async {
      final result = await router.execute(
        'call +919876543210',
        principal: ActionPrincipal.interactiveUi,
      );

      expect(result.requiresCallConfirmation, isTrue);
      expect(result.callConfirmation, isNotNull);
      expect(bridge.dialerCalls, 0);
    });

    test('explicit approval opens only the exact selected number once', () async {
      final result = await router.execute(
        'call +919876543210',
        principal: ActionPrincipal.interactiveUi,
      );
      final request = result.callConfirmation!;

      final approved = await router.confirmCall(
        request: request,
        selected: request.contacts.single,
        principal: ActionPrincipal.interactiveUi,
        userConfirmed: true,
      );
      expect(approved.message, contains('press Call'));
      expect(bridge.dialerCalls, 1);
      expect(bridge.lastDialedNumber, '+919876543210');

      expect(
        () => router.confirmCall(
          request: request,
          selected: request.contacts.single,
          principal: ActionPrincipal.interactiveUi,
          userConfirmed: true,
        ),
        throwsA(isA<ActionSecurityException>()),
      );
      expect(bridge.dialerCalls, 1);
    });

    test('cancelling a call does not open the dialer', () async {
      final result = await router.execute(
        'call +919876543210',
        principal: ActionPrincipal.interactiveUi,
      );
      final request = result.callConfirmation!;
      final cancelled = await router.confirmCall(
        request: request,
        selected: request.contacts.single,
        principal: ActionPrincipal.interactiveUi,
        userConfirmed: false,
      );
      expect(cancelled.message, contains('cancelled'));
      expect(bridge.dialerCalls, 0);
    });

    test('language model cannot launch an allowlisted app', () async {
      expect(
        () => router.execute(
          'open YouTube',
          principal: ActionPrincipal.languageModel,
        ),
        throwsA(isA<ActionSecurityException>()),
      );
      expect(bridge.launchCalls, 0);
    });

    test('verified voice enum alone does not grant device-action authority', () async {
      expect(
        () => router.execute(
          'open WhatsApp',
          principal: ActionPrincipal.verifiedVoiceSession,
        ),
        throwsA(isA<ActionSecurityException>()),
      );
      expect(bridge.launchCalls, 0);
    });

    test('audit records only principal and capability, never command or contact PII', () async {
      final result = await router.execute(
        'call Dad',
        principal: ActionPrincipal.interactiveUi,
      );
      final request = result.callConfirmation!;
      await router.confirmCall(
        request: request,
        selected: request.contacts.single,
        principal: ActionPrincipal.interactiveUi,
        userConfirmed: true,
      );

      expect(auditEvents.map((event) => event['event']), containsAll([
        'action_authorized',
        'call_confirmation_issued',
        'call_confirmation_accepted',
        'action_handoff_succeeded',
      ]));
      final encoded = jsonEncode(auditEvents);
      expect(encoded, isNot(contains('+919876543210')));
      expect(encoded, isNot(contains('Dad')));
      for (final event in auditEvents) {
        expect(event.keys, isNot(contains('query')));
        expect(event.keys, isNot(contains('number')));
        expect(event.keys, isNot(contains('contactId')));
      }
    });

    test('direct numbers with common punctuation are normalized before confirmation', () async {
      final result = await router.execute(
        'call +91 (98765) 43210',
        principal: ActionPrincipal.interactiveUi,
      );
      expect(result.callConfirmation!.contacts.single.number, '+919876543210');
      expect(bridge.dialerCalls, 0);
    });

    test('denied action is audited without dispatching the native bridge', () async {
      expect(
        () => router.execute(
          'open WhatsApp',
          principal: ActionPrincipal.languageModel,
        ),
        throwsA(isA<ActionSecurityException>()),
      );
      expect(bridge.launchCalls, 0);
      expect(auditEvents.single['event'], 'action_denied');
      expect(auditEvents.single['principal'], 'languageModel');
      expect(auditEvents.single['capability'], 'launchAllowlistedApp');
    });

    test('cancelled confirmation is audited and never opens the dialer', () async {
      final result = await router.execute(
        'call +919876543210',
        principal: ActionPrincipal.interactiveUi,
      );
      await router.cancelCall(
        result.callConfirmation!,
        principal: ActionPrincipal.interactiveUi,
      );
      expect(auditEvents.last['event'], 'call_confirmation_cancelled');
      expect(bridge.dialerCalls, 0);
      expect(jsonEncode(auditEvents), isNot(contains('+919876543210')));
    });

    test('an unavailable audit sink blocks an otherwise allowed native action', () async {
      router = ActionRouter(
        bridge: bridge,
        auditWriter: (event, details) async => throw StateError('journal unavailable'),
      );
      await expectLater(
        router.execute('open YouTube', principal: ActionPrincipal.interactiveUi),
        throwsA(isA<StateError>()),
      );
      expect(bridge.launchCalls, 0);
    });

    test('handoff failure records only the exception type', () async {
      bridge.launchError = FormatException('private native message');
      await expectLater(
        router.execute('open YouTube', principal: ActionPrincipal.interactiveUi),
        throwsA(isA<FormatException>()),
      );
      expect(auditEvents.last['event'], 'action_handoff_failed');
      expect(auditEvents.last['errorType'], 'FormatException');
      expect(jsonEncode(auditEvents), isNot(contains('private native message')));
    });

    test('failed confirmation-issued audit revokes the pending challenge', () async {
      final security = ActionSecurityService(random: Random(93));
      router = ActionRouter(
        bridge: bridge,
        security: security,
        auditWriter: (event, details) async {
          if (event == 'call_confirmation_issued') {
            throw StateError('audit storage unavailable');
          }
        },
      );

      await expectLater(
        router.execute(
          'call +919876543210',
          principal: ActionPrincipal.interactiveUi,
        ),
        throwsA(isA<StateError>()),
      );
      expect(security.pendingCallCount, 0);
      expect(bridge.dialerCalls, 0);
    });

    test('oversized call query is rejected before contact lookup', () async {
      final result = await router.execute(
        'call ${List<String>.filled(ActionSecurityService.maximumQueryCharacters + 1, 'x').join()}',
        principal: ActionPrincipal.interactiveUi,
      );
      expect(result.message, contains('too long'));
      expect(result.callConfirmation, isNull);
      expect(bridge.dialerCalls, 0);
    });

    test('normalizes Whisper punctuation, wake phrases, fillers, and Hinglish calls', () {
      expect(ActionRouter.normalizeSpokenCommand('Hey Noryx, open WhatsApp.'), 'open WhatsApp');
      expect(ActionRouter.normalizeSpokenCommand('[BLANK_AUDIO] Please open YouTube?'), 'open YouTube');
      expect(ActionRouter.normalizeSpokenCommand('Mummy ko call karo.'), 'call Mummy');
      expect(ActionRouter.normalizeSpokenCommand('WhatsApp kholo!'), 'open WhatsApp');
      expect(ActionRouter.normalizeSpokenCommand('Kesariya bajao.'), 'play Kesariya');
    });

    test('routes music playback commands directly to SpinWave external package', () async {
      final res = await router.execute(
        'Go to music player and play Believer.',
        principal: ActionPrincipal.interactiveUi,
      );
      expect(bridge.lastMusicQuery, 'Believer');
      expect(res.message, contains('SpinWave'));
    });

    test('prefers in-app Quick Contacts over Android ContactsContract and places direct call only after confirmation', () async {
      final savedRouter = ActionRouter(
        bridge: bridge,
        auditWriter: (event, details) async {
          auditEvents.add({'event': event, ...details});
        },
        savedContactLookup: (query) async => query.toLowerCase() == 'mummy'
            ? [
                const SavedContact(
                  id: 7,
                  name: 'Mummy',
                  aliases: 'mom, maa',
                  phoneNumber: '+919811112222',
                  directCallAllowed: true,
                  createdAt: 0,
                  updatedAt: 0,
                ),
              ]
            : const [],
        directCallPermissionChecker: () async => true,
      );

      final pending = await savedRouter.execute(
        'Hey Noryx, call Mummy.',
        principal: ActionPrincipal.interactiveUi,
      );
      expect(pending.fromSavedContacts, isTrue);
      expect(pending.directCallEligible, isTrue);
      expect(pending.requiresCallConfirmation, isTrue);
      expect(bridge.resolveCalls, 0); // Never rummaged through Android ContactsContract!
      expect(bridge.directCalls, 0); // Never dialed before explicit confirmation!

      final done = await savedRouter.confirmCall(
        request: pending.callConfirmation!,
        selected: pending.callConfirmation!.contacts.single,
        principal: ActionPrincipal.interactiveUi,
        userConfirmed: true,
        preferDirectCall: pending.directCallEligible,
      );
      expect(done.message, contains('Calling Mummy'));
      expect(bridge.directCalls, 1);
      expect(bridge.dialerCalls, 0);
      expect(bridge.lastDirectNumber, '+919811112222');
    });

    test('places instant direct call for unique Quick Contact when hands-free mode is enabled', () async {
      final savedRouter = ActionRouter(
        bridge: bridge,
        auditWriter: (event, details) async {
          auditEvents.add({'event': event, ...details});
        },
        savedContactLookup: (query) async => query.toLowerCase() == 'mummy'
            ? [
                const SavedContact(
                  id: 7,
                  name: 'Mummy',
                  aliases: 'mom, maa',
                  phoneNumber: '+919811112222',
                  directCallAllowed: true,
                  createdAt: 0,
                  updatedAt: 0,
                ),
              ]
            : const [],
        directCallPermissionChecker: () async => true,
      );

      final res = await savedRouter.execute(
        'Hey Noryx, call Mummy.',
        principal: ActionPrincipal.interactiveUi,
        allowInstantSavedDirectCall: true,
      );

      expect(res.handled, isTrue);
      expect(res.requiresCallConfirmation, isFalse);
      expect(res.fromSavedContacts, isTrue);
      expect(res.directCallEligible, isTrue);
      expect(res.message, 'Calling Mummy.');
      expect(bridge.resolveCalls, 0);
      expect(bridge.directCalls, 1);
      expect(bridge.dialerCalls, 0);
      expect(bridge.lastDirectNumber, '+919811112222');

      final eventNames = auditEvents.map((e) => e['event']).toList();
      expect(eventNames, containsAll([
        'action_authorized',
        'call_confirmation_issued',
        'call_confirmation_accepted',
        'action_handoff_succeeded',
      ]));
      final accepted = auditEvents.firstWhere((e) => e['event'] == 'call_confirmation_accepted');
      expect(accepted['handsFreeSavedContact'], isTrue);
      expect(accepted['directCall'], isTrue);
      expect(auditEvents.toString(), isNot(contains('+919811112222')));
      expect(auditEvents.toString(), isNot(contains('Mummy')));
    });

    test('still requires confirmation in hands-free mode when unsafe or ambiguous', () async {
      var directPerm = true;
      List<SavedContact> saved = [
        const SavedContact(
          id: 1,
          name: 'Rahul Home',
          aliases: 'rahul',
          phoneNumber: '+919800000001',
          directCallAllowed: true,
          createdAt: 0,
          updatedAt: 0,
        ),
        const SavedContact(
          id: 2,
          name: 'Rahul Work',
          aliases: 'rahul',
          phoneNumber: '+919800000002',
          directCallAllowed: true,
          createdAt: 0,
          updatedAt: 0,
        ),
      ];
      final guardedRouter = ActionRouter(
        bridge: bridge,
        auditWriter: (event, details) async {
          auditEvents.add({'event': event, ...details});
        },
        savedContactLookup: (_) async => saved,
        directCallPermissionChecker: () async => directPerm,
      );

      // 1. Multiple Quick Contacts match.
      final ambig = await guardedRouter.execute(
        'call Rahul',
        principal: ActionPrincipal.interactiveUi,
        allowInstantSavedDirectCall: true,
      );
      expect(ambig.requiresCallConfirmation, isTrue);
      expect(bridge.directCalls, 0);

      // 2. Single Quick Contact with directCallAllowed == false.
      saved = [
        const SavedContact(
          id: 3,
          name: 'Papa',
          aliases: 'dad',
          phoneNumber: '+919800000003',
          directCallAllowed: false,
          createdAt: 0,
          updatedAt: 0,
        ),
      ];
      final dialerOnly = await guardedRouter.execute(
        'call Papa',
        principal: ActionPrincipal.interactiveUi,
        allowInstantSavedDirectCall: true,
      );
      expect(dialerOnly.requiresCallConfirmation, isTrue);
      expect(bridge.directCalls, 0);

      // 3. CALL_PHONE permission missing.
      directPerm = false;
      saved = [
        const SavedContact(
          id: 4,
          name: 'Mummy',
          aliases: 'mom',
          phoneNumber: '+919811112222',
          directCallAllowed: true,
          createdAt: 0,
          updatedAt: 0,
        ),
      ];
      final noPerm = await guardedRouter.execute(
        'call Mummy',
        principal: ActionPrincipal.interactiveUi,
        allowInstantSavedDirectCall: true,
      );
      expect(noPerm.requiresCallConfirmation, isTrue);
      expect(bridge.directCalls, 0);

      // 4. Android ContactsContract fallback (not in Quick Contacts).
      directPerm = true;
      saved = const [];
      final fallback = await guardedRouter.execute(
        'call Dad',
        principal: ActionPrincipal.interactiveUi,
        allowInstantSavedDirectCall: true,
      );
      expect(fallback.requiresCallConfirmation, isTrue);
      expect(fallback.fromSavedContacts, isFalse);
      expect(bridge.directCalls, 0);

      // 5. Raw phone number.
      final rawNumber = await guardedRouter.execute(
        'call +919876543210',
        principal: ActionPrincipal.interactiveUi,
        allowInstantSavedDirectCall: true,
      );
      expect(rawNumber.requiresCallConfirmation, isTrue);
      expect(rawNumber.fromSavedContacts, isFalse);
      expect(bridge.directCalls, 0);

      // 6. Untrusted languageModel principal is denied outright.
      saved = [
        const SavedContact(
          id: 5,
          name: 'Mummy',
          aliases: 'mom',
          phoneNumber: '+919811112222',
          directCallAllowed: true,
          createdAt: 0,
          updatedAt: 0,
        ),
      ];
      await expectLater(
        () => guardedRouter.execute(
          'call Mummy',
          principal: ActionPrincipal.languageModel,
          allowInstantSavedDirectCall: true,
        ),
        throwsA(isA<ActionSecurityException>()),
      );
      expect(bridge.directCalls, 0);
    });
  });
}

class _FakeAndroidBridge extends AndroidBridge {
  int dialerCalls = 0;
  int directCalls = 0;
  int resolveCalls = 0;
  int launchCalls = 0;
  String? lastDialedNumber;
  String? lastDirectNumber;
  String? lastMusicQuery;
  Object? launchError;

  @override
  Future<String> playMusic(String query, {String packageName = 'com.vibeflow.music_player'}) async {
    lastMusicQuery = query;
    return 'intent_sent';
  }

  @override
  Future<bool> hasCallPhonePermission() async => false;

  @override
  Future<void> placeDirectCall(String number) async {
    directCalls++;
    lastDirectNumber = number;
  }

  @override
  Future<void> openDialer(String number) async {
    dialerCalls++;
    lastDialedNumber = number;
  }

  @override
  Future<void> launchApp(String packageName) async {
    launchCalls++;
    final error = launchError;
    if (error != null) throw error;
  }

  @override
  Future<String?> launchAppByName(String query) async {
    launchCalls++;
    return query.trim().isEmpty ? null : 'Instagram';
  }

  @override
  Future<List<ContactMatch>> resolveContacts(String query) async {
    resolveCalls++;
    return [
      const ContactMatch(
        id: 'contact-42',
        name: 'Dad',
        number: '+919876543210',
      ),
    ];
  }
}
