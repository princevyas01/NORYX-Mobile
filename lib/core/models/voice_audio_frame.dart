import 'dart:typed_data';

/// One short, mono PCM16 frame delivered by the Android microphone service.
/// Audio is transient and is never written to disk or the runtime journal.
class VoiceAudioFrame {
  const VoiceAudioFrame({
    required this.sequence,
    required this.sampleRate,
    required this.pcm16,
  });

  final int sequence;
  final int sampleRate;
  final Uint8List pcm16;

  static const int maxFrameBytes = 8192;

  factory VoiceAudioFrame.fromEvent(Object? value) {
    if (value is! Map) {
      throw const FormatException('Voice audio event must be a map.');
    }
    final sequence = value['sequence'];
    final sampleRate = value['sampleRate'];
    final bytes = value['pcm16'];
    if (sequence is! int || sequence < 0) {
      throw const FormatException('Voice audio sequence is invalid.');
    }
    if (sampleRate != 16000) {
      throw const FormatException('NORYX voice audio must be 16 kHz.');
    }
    if (bytes is! Uint8List || bytes.isEmpty || bytes.length.isOdd || bytes.length > maxFrameBytes) {
      throw const FormatException('Voice audio PCM16 payload is empty, malformed, or exceeds the frame bound.');
    }
    return VoiceAudioFrame(sequence: sequence, sampleRate: sampleRate, pcm16: bytes);
  }
}


/// Rejects dropped, duplicated, or reordered native frames instead of feeding
/// discontinuous audio into a streaming KWS decoder.
class VoiceAudioSequenceGuard {
  int _nextSequence = 0;

  int get nextExpectedSequence => _nextSequence;

  void reset() => _nextSequence = 0;

  void accept(VoiceAudioFrame frame) {
    if (frame.sequence != _nextSequence) {
      throw FormatException(
        'Microphone frame sequence gap: expected $_nextSequence, received ${frame.sequence}.',
      );
    }
    _nextSequence++;
  }
}
