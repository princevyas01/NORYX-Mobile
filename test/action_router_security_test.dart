import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/models/noryx_state.dart';
import 'package:noryx_mobile/core/services/action_router.dart';
import 'package:noryx_mobile/core/services/action_security_service.dart';
import 'package:noryx_mobile/core/services/android_bridge.dart';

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
  });
}

class _FakeAndroidBridge extends AndroidBridge {
  int dialerCalls = 0;
  int launchCalls = 0;
  String? lastDialedNumber;
  Object? launchError;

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
  Future<List<ContactMatch>> resolveContacts(String query) async => [
        const ContactMatch(
          id: 'contact-42',
          name: 'Dad',
          number: '+919876543210',
        ),
      ];
}
