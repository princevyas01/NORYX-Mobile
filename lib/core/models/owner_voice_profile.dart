import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// Enrollment material stored only through the encrypted secure-storage API.
/// A profile in this format is NOT an authorization credential until threshold
/// calibration and replay/liveness assessment have been completed.
class OwnerVoiceProfile {
  const OwnerVoiceProfile({
    required this.version,
    required this.createdAt,
    required this.modelSha256,
    required this.embeddingDimension,
    required this.embeddings,
    required this.calibrationStatus,
  });

  static const int currentVersion = 1;
  static const int minimumSamples = 5;
  static const int maximumSamples = 8;
  static const int maximumDimension = 2048;
  static const String pendingCalibration = 'pending_negative_trials_and_replay_review';

  final int version;
  final DateTime createdAt;
  final String modelSha256;
  final int embeddingDimension;
  final List<Float32List> embeddings;
  final String calibrationStatus;

  OwnerVoiceProfile validated() {
    if (version != currentVersion) throw const FormatException('Unsupported owner voice profile version.');
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(modelSha256)) {
      throw const FormatException('Owner voice profile model fingerprint is invalid.');
    }
    if (embeddingDimension <= 0 || embeddingDimension > maximumDimension) {
      throw const FormatException('Owner voice embedding dimension is outside the supported bound.');
    }
    if (embeddings.length < minimumSamples || embeddings.length > maximumSamples) {
      throw const FormatException('Owner voice profile requires five to eight enrollment samples.');
    }
    if (calibrationStatus != pendingCalibration) {
      throw const FormatException('Owner voice profile calibration state is not recognized.');
    }
    for (final vector in embeddings) {
      if (vector.length != embeddingDimension) {
        throw const FormatException('Owner voice embedding dimensions do not match the profile.');
      }
      var normSquared = 0.0;
      for (final value in vector) {
        if (!value.isFinite) throw const FormatException('Owner voice embedding contains a non-finite value.');
        normSquared += value * value;
      }
      final norm = math.sqrt(normSquared);
      if (!norm.isFinite || norm < 0.999 || norm > 1.001) {
        throw const FormatException('Owner voice embedding is not L2-normalized.');
      }
    }
    return this;
  }

  Map<String, Object?> toJson() => {
        'version': version,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'modelSha256': modelSha256,
        'embeddingDimension': embeddingDimension,
        'embeddings': embeddings.map((vector) => base64Encode(vector.buffer.asUint8List(
          vector.offsetInBytes,
          vector.lengthInBytes,
        ))).toList(growable: false),
        'calibrationStatus': calibrationStatus,
      };

  String encode() => jsonEncode(toJson());

  factory OwnerVoiceProfile.decode(String source) {
    final decoded = jsonDecode(source);
    if (decoded is! Map<String, dynamic>) throw const FormatException('Owner voice profile is not a JSON object.');
    final rawVectors = decoded['embeddings'];
    if (rawVectors is! List || rawVectors.length > maximumSamples) {
      throw const FormatException('Owner voice profile contains an invalid embedding list.');
    }
    final dimension = decoded['embeddingDimension'];
    if (dimension is! int || dimension <= 0 || dimension > maximumDimension) {
      throw const FormatException('Owner voice profile dimension is invalid.');
    }
    final vectors = <Float32List>[];
    for (final raw in rawVectors) {
      if (raw is! String || raw.length > maximumDimension * 8) {
        throw const FormatException('Owner voice embedding encoding is invalid or too large.');
      }
      final bytes = base64Decode(raw);
      if (bytes.length != dimension * 4) {
        throw const FormatException('Owner voice embedding byte length does not match its dimension.');
      }
      final data = ByteData.sublistView(bytes);
      final vector = Float32List(dimension);
      for (var index = 0; index < dimension; index++) {
        vector[index] = data.getFloat32(index * 4, Endian.host);
      }
      vectors.add(vector);
    }
    final timestamp = DateTime.tryParse('${decoded['createdAt'] ?? ''}');
    final hash = decoded['modelSha256'];
    final status = decoded['calibrationStatus'];
    if (timestamp == null || hash is! String || status is! String) {
      throw const FormatException('Owner voice profile metadata is incomplete.');
    }
    return OwnerVoiceProfile(
      version: decoded['version'] is int ? decoded['version'] as int : -1,
      createdAt: timestamp,
      modelSha256: hash,
      embeddingDimension: dimension,
      embeddings: vectors,
      calibrationStatus: status,
    ).validated();
  }
}
