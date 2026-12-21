import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/bridges/noryx_action_bridge.dart';
import 'package:noryx_mobile/core/bridges/noryx_speaker_bridge.dart';

void main() {
  group('M011 NoryxSpeakerStatus contract', () {
    test('always forces mayAuthorizeAction to false even if raw map says true', () {
      final status = NoryxSpeakerStatus.fromMap({
        'encryptedStoreReady': true,
        'profileCount': 2,
        'embeddingEngineAttached': false,
        'mayAuthorizeAction': true, // Malicious or buggy native response.
        'encryption': 'AndroidKeyStore AES-256-GCM per profile',
      });
      expect(status.encryptedStoreReady, isTrue);
      expect(status.profileCount, 2);
      expect(status.embeddingEngineAttached, isFalse);
      expect(status.mayAuthorizeAction, isFalse);
    });

    test('handles empty status map safely', () {
      final status = NoryxSpeakerStatus.fromMap(const {});
      expect(status.encryptedStoreReady, isFalse);
      expect(status.profileCount, 0);
      expect(status.mayAuthorizeAction, isFalse);
    });
  });

  group('M016 NoryxActionBridge contracts', () {
    test('rejects arbitrary permission strings outside contacts and torch', () {
      expect(
        () => NoryxActionBridge.instance.requestPermissionFor('CALL_PHONE'),
        throwsArgumentError,
      );
      expect(
        () => NoryxActionBridge.instance.requestPermissionFor('SEND_SMS'),
        throwsArgumentError,
      );
      expect(
        () => NoryxActionBridge.instance.requestPermissionFor('MANAGE_EXTERNAL_STORAGE'),
        throwsArgumentError,
      );
    });

    test('parses permission result states accurately', () {
      const granted = NoryxActionPermissionResult(status: 'granted', feature: 'contacts');
      expect(granted.granted, isTrue);
      expect(granted.requiresRationale, isFalse);
      expect(granted.requiresSettings, isFalse);

      const rationale = NoryxActionPermissionResult(status: 'needs_rationale', feature: 'torch');
      expect(rationale.granted, isFalse);
      expect(rationale.requiresRationale, isTrue);
      expect(rationale.requiresSettings, isFalse);

      const settings = NoryxActionPermissionResult(status: 'settings_required', feature: 'contacts');
      expect(settings.granted, isFalse);
      expect(settings.requiresRationale, isFalse);
      expect(settings.requiresSettings, isTrue);
    });

    test('parses prepared action metadata safely with fail-closed defaults', () {
      final empty = NoryxPreparedAction.fromMap(const {});
      expect(empty.decision, 'DENIED');
      expect(empty.risk, 'UNKNOWN');
      expect(empty.route, 'UNSUPPORTED');
      expect(empty.requiresDeviceAuthentication, isFalse);
    });
  });
}
