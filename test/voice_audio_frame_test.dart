import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/models/voice_audio_frame.dart';
import 'package:noryx_mobile/core/services/pcm16_decoder.dart';

void main() {
  group('PCM16 frame contract', () {
    test('decodes little-endian signed PCM16 to normalized float samples', () {
      final data = ByteData(10)
        ..setInt16(0, -32768, Endian.little)
        ..setInt16(2, -16384, Endian.little)
        ..setInt16(4, 0, Endian.little)
        ..setInt16(6, 16384, Endian.little)
        ..setInt16(8, 32767, Endian.little);
      final samples = decodePcm16Le(data.buffer.asUint8List());
      expect(samples, hasLength(5));
      expect(samples[0], -1.0);
      expect(samples[1], closeTo(-0.5, 0.0001));
      expect(samples[2], 0.0);
      expect(samples[3], closeTo(0.5, 0.0001));
      expect(samples[4], 1.0);
    });

    test('rejects empty and odd-length PCM frames', () {
      expect(() => decodePcm16Le(Uint8List(0)), throwsFormatException);
      expect(() => decodePcm16Le(Uint8List.fromList([0])), throwsFormatException);
    });

    test('rejects non-16 kHz or malformed event payloads', () {
      expect(
        () => VoiceAudioFrame.fromEvent({'sequence': 1, 'sampleRate': 48000, 'pcm16': Uint8List.fromList([0, 0])}),
        throwsFormatException,
      );
      expect(
        () => VoiceAudioFrame.fromEvent({'sequence': -1, 'sampleRate': 16000, 'pcm16': Uint8List.fromList([0, 0])}),
        throwsFormatException,
      );
      expect(
        () => VoiceAudioFrame.fromEvent({'sequence': 1, 'sampleRate': 16000, 'pcm16': Uint8List.fromList([0])}),
        throwsFormatException,
      );
    });


    test('sequence guard accepts ordered frames and rejects loss or duplication', () {
      final guard = VoiceAudioSequenceGuard();
      VoiceAudioFrame frame(int sequence) => VoiceAudioFrame(
            sequence: sequence,
            sampleRate: 16000,
            pcm16: Uint8List.fromList([0, 0]),
          );
      guard.accept(frame(0));
      guard.accept(frame(1));
      expect(guard.nextExpectedSequence, 2);
      expect(() => guard.accept(frame(1)), throwsFormatException);
      expect(() => guard.accept(frame(3)), throwsFormatException);
      guard.reset();
      expect(guard.nextExpectedSequence, 0);
      guard.accept(frame(0));
    });

    test('rejects an oversized native frame before PCM allocation', () {
      expect(
        () => VoiceAudioFrame.fromEvent({
          'sequence': 0,
          'sampleRate': 16000,
          'pcm16': Uint8List(VoiceAudioFrame.maxFrameBytes + 2),
        }),
        throwsFormatException,
      );
    });
  });
}
