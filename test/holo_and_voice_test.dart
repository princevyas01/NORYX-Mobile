import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/models/kws_model_pack.dart';
import 'package:noryx_mobile/core/models/recommended_model_catalog.dart';
import 'package:noryx_mobile/core/services/noryx_tts_service.dart';
import 'package:noryx_mobile/core/services/owner_voice_service.dart';
import 'package:noryx_mobile/features/holo/noryx_holo_controller.dart';
import 'package:noryx_mobile/features/holo/noryx_holo_dataset.dart';

void main() {
  group('j2.0 Golden Hologram Entity port', () {
    test('builds deterministic 8-layer geometry matching seed 20261214', () {
      final a = buildReferenceHologram();
      final b = buildReferenceHologram();

      expect(a.pointCount, equals(b.pointCount));
      expect(a.pointCount, greaterThan(5000));
      expect(a.lineCount, equals(b.lineCount));
      expect(a.lineCount, greaterThan(1000));
      expect(a.positions[0], equals(b.positions[0]));

      final uniqueLayers = a.layers.toSet();
      expect(
        uniqueLayers,
        containsAll([
          layerCore,
          layerOrbitEquator,
          layerOrbitMeridian,
          layerOrbitMid,
          layerOrbitInner,
          layerSpoke,
          layerFilament,
          layerShell,
        ]),
      );
    });

    test('NoryxHoloController smoothly interpolates state targets', () {
      final ctrl = NoryxHoloController();
      ctrl.setState(AssistantHoloState.wakeDetected);
      final p1 = ctrl.step(0.05);
      expect(p1.coreGlow, greaterThan(0.95));
      expect(p1.scanIntensity, greaterThan(0.2));
      expect(p1.ringAlignment, greaterThan(0.2));

      ctrl.setState(AssistantHoloState.verifyingOwner);
      for (var i = 0; i < 10; i++) {
        ctrl.step(0.05);
      }
      expect(ctrl.snapshot().scanIntensity, greaterThan(0.9));

      ctrl.setState(AssistantHoloState.error);
      for (var i = 0; i < 10; i++) {
        ctrl.step(0.05);
      }
      expect(ctrl.snapshot().warningMix, greaterThan(0.7));
    });
  });

  group('OwnerVoiceService DSP helpers', () {
    test('energyTrim strips leading and trailing silence while retaining speech', () {
      final signal = Float32List(3200);
      // Put speech-level samples in frames 4..6 (indices 1280..2240)
      for (var i = 1280; i < 2240; i++) {
        signal[i] = (i % 2 == 0) ? 0.2 : -0.2;
      }
      final trimmed = OwnerVoiceService.energyTrim(signal);
      expect(trimmed.length, greaterThanOrEqualTo(960));
      expect(trimmed.length, lessThan(signal.length));
    });

    test('energyTrim returns empty buffer on silence', () {
      final silence = Float32List(3200);
      expect(OwnerVoiceService.energyTrim(silence), isEmpty);
    });
  });

  group('KWS catalog regression guard', () {
    test('uses standard dynamic-shape GigaSpeech archive (all INT8) and blocks crashing mobile encoder', () {
      final kws = kRecommendedRoleModels.where((m) => m.id == 'kws-gigaspeech-3.3m').single;
      expect(kws.fileName, 'sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01.tar.bz2');
      expect(kws.fileName.contains('-mobile'), isFalse);
      expect(kws.expectedSha256, 'f170013b4716e41b62b9bfd809687c207cef798ef9bc6534d524e17af9b6561a');
      expect(kws.extractFileNames, contains('decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx'));
      expect(
        KwsModelPack.incompatibleEncoderSha256,
        contains('7d5a25fbc14b423074fe0c58e1be388ccf3f1a815c649980232a0c47f81875e4'),
      );
    });
  });

  group('NoryxTtsService text sanitizer', () {
    test('strips markdown/URLs and expands percent for natural offline speech', () {
      expect(
        NoryxTtsService.prepareForSpeech('**Battery:** 85% · See https://example.com'),
        'Battery: 85 percent , See link',
      );
    });
  });
}
