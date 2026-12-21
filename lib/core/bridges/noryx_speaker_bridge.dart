import 'package:flutter/services.dart';

/// Dart client for M011 encrypted local speaker profile storage.
///
/// SECURITY INVARIANT: Speaker matching is low-trust personalization only.
/// [mayAuthorizeAction] is always false; speaker voice matching never unlocks
/// calls, SMS, emails, payments, deletions, or device settings.
class NoryxSpeakerStatus {
  const NoryxSpeakerStatus({
    required this.encryptedStoreReady,
    required this.profileCount,
    required this.embeddingEngineAttached,
    required this.mayAuthorizeAction,
    required this.encryption,
  });

  final bool encryptedStoreReady;
  final int profileCount;
  final bool embeddingEngineAttached;
  final bool mayAuthorizeAction;
  final String encryption;

  factory NoryxSpeakerStatus.fromMap(Map<Object?, Object?> raw) {
    return NoryxSpeakerStatus(
      encryptedStoreReady: raw['encryptedStoreReady'] == true,
      profileCount: (raw['profileCount'] as num?)?.toInt() ?? 0,
      embeddingEngineAttached: raw['embeddingEngineAttached'] == true,
      mayAuthorizeAction: false, // Hard invariant: never trust speaker match for auth.
      encryption: raw['encryption']?.toString() ?? 'unknown',
    );
  }
}

class NoryxSpeakerBridge {
  NoryxSpeakerBridge._();

  static final instance = NoryxSpeakerBridge._();
  static const _channel = MethodChannel('com.noryx.mobile/speaker');

  Future<NoryxSpeakerStatus> status() async {
    final raw = await _channel.invokeMethod<Map<Object?, Object?>>('status');
    return NoryxSpeakerStatus.fromMap(raw ?? const {});
  }

  Future<List<String>> listProfiles() async {
    final raw = await _channel.invokeListMethod<dynamic>('listProfiles');
    return (raw ?? const []).map((e) => e.toString()).toList(growable: false);
  }

  Future<bool> deleteProfile(String profileId) async {
    return await _channel.invokeMethod<bool>(
          'deleteProfile',
          {'profileId': profileId},
        ) ??
        false;
  }

  Future<bool> deleteAllProfiles() async {
    return await _channel.invokeMethod<bool>('deleteAllProfiles') ?? false;
  }
}
