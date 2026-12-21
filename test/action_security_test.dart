import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/models/noryx_state.dart';
import 'package:noryx_mobile/core/services/action_security_service.dart';

void main() {
  group('ActionSecurityService', () {
    late DateTime now;
    late ActionSecurityService security;

    setUp(() {
      now = DateTime.utc(2026, 12, 20, 12);
      security = ActionSecurityService(
        clock: () => now,
        random: Random(17),
      );
    });

    ContactMatch dad() => const ContactMatch(
          id: '42',
          name: 'Dad',
          number: '+919876543210',
        );

    PendingCallConfirmation challenge({List<ContactMatch>? contacts}) =>
        security.createCallConfirmation(
          principal: ActionPrincipal.interactiveUi,
          query: 'Dad',
          candidates: contacts ?? [dad()],
        );

    test('only interactive UI can request a supported device action', () {
      for (final principal in [
        ActionPrincipal.verifiedVoiceSession,
        ActionPrincipal.languageModel,
        ActionPrincipal.backgroundAutomation,
        ActionPrincipal.externalIntegration,
      ]) {
        expect(
          () => security.requireAllowed(
            principal: principal,
            capability: ActionCapability.launchAllowlistedApp,
          ),
          throwsA(isA<ActionSecurityException>()),
        );
      }
      const explicitlyAllowed = <ActionCapability>{
        ActionCapability.launchAllowlistedApp,
        ActionCapability.readDeviceDiagnostics,
        ActionCapability.readAccessibleScreen,
        ActionCapability.createLocalNote,
        ActionCapability.searchLocalNotes,
        ActionCapability.openAndroidSettings,
        ActionCapability.requestPhoneDialer,
      };
      for (final capability in ActionCapability.values) {
        expect(
          () => security.requireAllowed(
            principal: ActionPrincipal.interactiveUi,
            capability: capability,
          ),
          explicitlyAllowed.contains(capability)
              ? returnsNormally
              : throwsA(isA<ActionSecurityException>()),
          reason: 'Unexpected UI policy for ${capability.name}',
        );
      }
    });

    test('unimplemented consequential actions remain denied for UI too', () {
      for (final capability in [
        ActionCapability.sendMessage,
        ActionCapability.sendEmail,
        ActionCapability.payment,
        ActionCapability.deleteUserData,
        ActionCapability.changeSecuritySettings,
      ]) {
        expect(
          () => security.requireAllowed(
            principal: ActionPrincipal.interactiveUi,
            capability: capability,
          ),
          throwsA(isA<ActionSecurityException>()),
        );
      }
    });

    test('creates an expiring one-use challenge with normalized candidate', () {
      final request = challenge(
        contacts: const [
          ContactMatch(id: '42', name: ' Dad ', number: '+91 98765-43210'),
        ],
      );
      expect(request.id, hasLength(32));
      expect(request.expiresAt, now.add(ActionSecurityService.confirmationLifetime));
      expect(request.contacts.single.name, 'Dad');
      expect(request.contacts.single.number, '+919876543210');
      expect(security.pendingCallCount, 1);

      final approved = security.authorizeConfirmedCall(
        principal: ActionPrincipal.interactiveUi,
        request: request,
        selected: request.contacts.single,
        userConfirmed: true,
      );
      expect(approved.number, '+919876543210');
      expect(security.pendingCallCount, 0);
      expect(
        () => security.authorizeConfirmedCall(
          principal: ActionPrincipal.interactiveUi,
          request: request,
          selected: request.contacts.single,
          userConfirmed: true,
        ),
        throwsA(isA<ActionSecurityException>()),
      );
    });

    test('rejects voice, model and background principals at confirmation time', () {
      final request = challenge();
      expect(
        () => security.authorizeConfirmedCall(
          principal: ActionPrincipal.languageModel,
          request: request,
          selected: request.contacts.single,
          userConfirmed: true,
        ),
        throwsA(isA<ActionSecurityException>()),
      );
      expect(security.pendingCallCount, 1);
      expect(
        () => security.authorizeConfirmedCall(
          principal: ActionPrincipal.verifiedVoiceSession,
          request: request,
          selected: request.contacts.single,
          userConfirmed: true,
        ),
        throwsA(isA<ActionSecurityException>()),
      );
    });

    test('rejects a contact or number not in the original resolved candidate set', () {
      final request = challenge();
      expect(
        () => security.authorizeConfirmedCall(
          principal: ActionPrincipal.interactiveUi,
          request: request,
          selected: const ContactMatch(
            id: '42',
            name: 'Dad',
            number: '+911111111111',
          ),
          userConfirmed: true,
        ),
        throwsA(isA<ActionSecurityException>()),
      );
      // A mismatched attempt consumes the challenge rather than allowing a retry.
      expect(security.pendingCallCount, 0);
    });

    test('expires challenges at the exact two-minute boundary', () {
      final request = challenge();
      now = now.add(ActionSecurityService.confirmationLifetime);
      expect(
        () => security.authorizeConfirmedCall(
          principal: ActionPrincipal.interactiveUi,
          request: request,
          selected: request.contacts.single,
          userConfirmed: true,
        ),
        throwsA(isA<ActionSecurityException>()),
      );
      expect(security.pendingCallCount, 0);
    });

    test('explicit cancellation consumes the challenge', () {
      final request = challenge();
      expect(
        () => security.authorizeConfirmedCall(
          principal: ActionPrincipal.interactiveUi,
          request: request,
          selected: request.contacts.single,
          userConfirmed: false,
        ),
        throwsA(isA<ActionSecurityException>()),
      );
      expect(security.pendingCallCount, 0);
    });

    test('refuses malformed contacts and impossible request sizes', () {
      expect(
        () => challenge(contacts: const [
          ContactMatch(id: '42', name: 'Dad', number: '123'),
        ]),
        throwsA(isA<ActionSecurityException>()),
      );
      expect(
        () => security.createCallConfirmation(
          principal: ActionPrincipal.interactiveUi,
          query: List<String>.filled(
            ActionSecurityService.maximumQueryCharacters + 1,
            'x',
          ).join(),
          candidates: [dad()],
        ),
        throwsA(isA<ActionSecurityException>()),
      );
      expect(
        () => challenge(contacts: List<ContactMatch>.generate(
          ActionSecurityService.maximumCallCandidates + 1,
          (index) => ContactMatch(
            id: '$index',
            name: 'Contact $index',
            number: '+9198765432${index.toString().padLeft(2, '0')}',
          ),
        )),
        throwsA(isA<ActionSecurityException>()),
      );
    });

    test('contact labels strip bidi controls and collapse injected newlines', () {
      final request = challenge(
        contacts: [
          const ContactMatch(
            id: 'spoofed-label',
            name: 'Dad\u202E\n+1\tMobile',
            number: '+919876543210',
          ),
        ],
      );
      expect(request.contacts.single.name, 'Dad +1 Mobile');
      expect(request.contacts.single.name, isNot(contains('\u202E')));
      expect(request.contacts.single.name, isNot(contains('\n')));
    });

    test('unreasonably long contact labels are rejected', () {
      expect(
        () => challenge(
          contacts: [
            ContactMatch(
              id: 'too-long',
              name: 'N' * (ActionSecurityService.maximumRawContactNameCharacters + 1),
              number: '+919876543210',
            ),
          ],
        ),
        throwsA(isA<ActionSecurityException>()),
      );
    });

    test('duplicate contact-number candidates are de-duplicated', () {
      final request = challenge(contacts: [dad(), dad()]);
      expect(request.contacts, hasLength(1));
    });

    test('bounds the number of outstanding confirmation challenges', () {
      for (var index = 0;
          index < ActionSecurityService.maximumPendingCallConfirmations;
          index++) {
        security.createCallConfirmation(
          principal: ActionPrincipal.interactiveUi,
          query: 'Dad $index',
          candidates: [dad()],
        );
      }
      expect(
        () => challenge(),
        throwsA(isA<ActionSecurityException>()),
      );
      expect(
        security.pendingCallCount,
        ActionSecurityService.maximumPendingCallConfirmations,
      );
    });

    test('does not expose a mutable candidate collection', () {
      final request = challenge();
      expect(
        () => request.contacts.add(dad()),
        throwsA(isA<UnsupportedError>()),
      );
    });

  });
}

