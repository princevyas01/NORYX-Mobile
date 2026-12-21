import 'dart:typed_data';

/// Converts little-endian signed PCM16 samples to normalized float samples.
Float32List decodePcm16Le(Uint8List bytes) {
  if (bytes.isEmpty || bytes.length.isOdd) {
    throw const FormatException('PCM16 data must contain a non-empty even number of bytes.');
  }
  final data = ByteData.sublistView(bytes);
  final samples = Float32List(bytes.length ~/ 2);
  for (var i = 0; i < samples.length; i++) {
    final sample = data.getInt16(i * 2, Endian.little);
    samples[i] = sample < 0 ? sample / 32768.0 : sample / 32767.0;
  }
  return samples;
}
