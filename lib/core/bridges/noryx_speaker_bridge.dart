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

class StoredSpeakerProfile {
  const StoredSpeakerProfile({
    required this.profileId,
    required this.engineId,
    required this.modelSha256,
    required this.createdAtEpochMs,
    required this.embedding,
  });

  final String profileId;
  final String engineId;
  final String modelSha256;
  final int createdAtEpochMs;
  final List<double> embedding;

  factory StoredSpeakerProfile.fromMap(Map<Object?, Object?> raw) => StoredSpeakerProfile(
        profileId: raw['profileId']?.toString() ?? '',
        engineId: raw['engineId']?.toString() ?? '',
        modelSha256: raw['modelSha256']?.toString() ?? '',
        createdAtEpochMs: (raw['createdAtEpochMs'] as num?)?.toInt() ?? 0,
        embedding: (raw['embedding'] as List? ?? const [])
            .whereType<num>()
            .map((e) => e.toDouble())
            .toList(growable: false),
      );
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

  Future<String> saveProfile({
    required String engineId,
    required String modelSha256,
    required List<double> embedding,
  }) async {
    final id = await _channel.invokeMethod<String>('saveProfile', {
      'engineId': engineId,
      'modelSha256': modelSha256,
      'embedding': embedding,
    });
    if (id == null || id.isEmpty) {
      throw PlatformException(code: 'SAVE_FAILED', message: 'Encrypted speaker store returned no profile ID.');
    }
    return id;
  }

  Future<List<StoredSpeakerProfile>> loadProfiles() async {
    final raw = await _channel.invokeListMethod<dynamic>('loadProfiles');
    return (raw ?? const [])
        .whereType<Map>()
        .map((m) => StoredSpeakerProfile.fromMap(Map<Object?, Object?>.from(m)))
        .toList(growable: false);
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
