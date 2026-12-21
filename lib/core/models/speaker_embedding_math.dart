import 'dart:math' as math;
import 'dart:typed_data';

class SpeakerEmbeddingMath {
  const SpeakerEmbeddingMath._();

  static Float32List normalize(Float32List vector) {
    if (vector.isEmpty || vector.length > 2048) {
      throw const FormatException('Speaker embedding has an invalid dimension.');
    }
    var normSquared = 0.0;
    for (final value in vector) {
      if (!value.isFinite) throw const FormatException('Speaker embedding contains a non-finite value.');
      normSquared += value * value;
    }
    final norm = math.sqrt(normSquared);
    if (!norm.isFinite || norm < 1e-8) {
      throw const FormatException('Speaker embedding has zero or invalid magnitude.');
    }
    final normalized = Float32List(vector.length);
    for (var index = 0; index < vector.length; index++) {
      normalized[index] = vector[index] / norm;
    }
    return normalized;
  }

  static double cosineSimilarity(Float32List left, Float32List right) {
    if (left.isEmpty || left.length != right.length || left.length > 2048) {
      throw const FormatException('Speaker embeddings have incompatible dimensions.');
    }
    var dot = 0.0;
    var leftNorm = 0.0;
    var rightNorm = 0.0;
    for (var index = 0; index < left.length; index++) {
      final a = left[index];
      final b = right[index];
      if (!a.isFinite || !b.isFinite) throw const FormatException('Speaker embedding contains a non-finite value.');
      dot += a * b;
      leftNorm += a * a;
      rightNorm += b * b;
    }
    final denominator = math.sqrt(leftNorm * rightNorm);
    if (!denominator.isFinite || denominator < 1e-8) {
      throw const FormatException('Speaker embedding has zero or invalid magnitude.');
    }
    final score = dot / denominator;
    if (!score.isFinite) throw const FormatException('Speaker similarity is not finite.');
    return score.clamp(-1.0, 1.0).toDouble();
  }

  static double meanBestSimilarity(Float32List candidate, List<Float32List> references) {
    if (references.isEmpty) throw const FormatException('No enrolled speaker embeddings are available.');
    var sum = 0.0;
    for (final reference in references) {
      sum += cosineSimilarity(candidate, reference);
    }
    return sum / references.length;
  }
}
