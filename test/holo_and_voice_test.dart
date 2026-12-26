import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/models/kws_model_pack.dart';
import 'package:noryx_mobile/core/models/noryx_state.dart';
import 'package:noryx_mobile/core/models/recommended_model_catalog.dart';
import 'package:noryx_mobile/core/services/local_runtime_preferences.dart';
import 'package:noryx_mobile/core/services/noryx_tts_service.dart';
import 'package:noryx_mobile/core/services/owner_voice_service.dart';
import 'package:noryx_mobile/features/holo/noryx_holo_controller.dart';
import 'package:noryx_mobile/features/holo/noryx_holo_dataset.dart';

class _MemKv implements KeyValueStorage {
  final Map<String, String> _data = {};
  @override
  Future<void> delete(String key) async => _data.remove(key);
  @override
  Future<String?> read(String key) async => _data[key];
  @override
  Future<void> write(String key, String value) async => _data[key] = value;
}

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

    test('converts em-dashes and ellipses for smoother Kokoro v1.0 prosody', () {
      expect(
        NoryxTtsService.prepareForSpeech('Done — opening WhatsApp… ready now.'),
        'Done , opening WhatsApp. ready now.',
      );
    });

    test('splits multi-sentence replies into chunked playback units and merges tiny fragments', () {
      final chunks = NoryxTtsService.splitIntoSpeechChunks(
        'Sure. Your battery is at seventy two percent right now and charging smoothly. Would you like me to turn on power saver mode too?',
      );
      expect(chunks.length, equals(2));
      expect(chunks.first, startsWith('Sure. Your battery'));
      expect(chunks.last, startsWith('Would you like'));
    });

    test('soft-splits overly long single sentence at comma/semicolon boundary', () {
      const longSentence =
          'Your device has four gigabytes of free memory available right now, '
          'storage is looking healthy with plenty of space left, '
          'and the battery should easily last through the evening.';
      final chunks = NoryxTtsService.splitIntoSpeechChunks(longSentence, maxChunkChars: 110);
      expect(chunks.length, greaterThanOrEqualTo(2));
      for (final c in chunks) {
        expect(c.length, lessThanOrEqualTo(110));
      }
    });
  });

  group('English-only voice upgrade metadata and prefs', () {
    test('defines local bundled English voice packs and retired IDs', () {
      final asrIds = localBundledVoiceEntriesForRole(ModelRole.asr).map((e) => e.id).toSet();
      final ttsIds = localBundledVoiceEntriesForRole(ModelRole.tts).map((e) => e.id).toSet();
      expect(asrIds, equals({kBundledDistilSmallEnId}));
      expect(ttsIds, equals({kBundledKokoroV1EnId}));
      expect(
        kRetiredBundledModelIds,
        containsAll([
          'asr-whisper-base-int8',
          'asr-whisper-base-en-robust-int8',
          'tts-kokoro-en-int8',
          'tts-piper-hi-rohan-int8',
        ]),
      );
    });

    test('persists valid Kokoro v1.0 speaker IDs and defaults to af_heart (sid=3)', () async {
      final prefs = LocalRuntimePreferences.forTesting(_MemKv());
      expect(await prefs.readKokoroSpeakerId(), equals(3));
      await prefs.saveKokoroSpeakerId(26);
      expect(await prefs.readKokoroSpeakerId(forceRefresh: true), equals(26));
      await prefs.saveKokoroSpeakerId(999);
      expect(await prefs.readKokoroSpeakerId(forceRefresh: true), equals(3));
    });

    test('bundled KWS keywords.txt ships all 27 Hey Jarvis variants and passes KwsModelPack.inspect', () async {
      final dir = Directory('android/app/src/main/assets/bundled_models/models/kws/active');
      if (!dir.existsSync()) return;
      final file = File('${dir.path}/keywords.txt');
      final lines = file.readAsLinesSync().where((l) => l.trim().isNotEmpty).toList();
      expect(lines.length, equals(27));
      expect(lines.length, lessThanOrEqualTo(KwsModelPack.maxKeywordLines));
      expect(lines.every((l) => l.endsWith('@HEY_JARVIS') || l.endsWith('@JARVIS')), isTrue);

      final tmp = await Directory.systemTemp.createTemp('noryx_kws_inspect_');
      try {
        final entries = <Map<String, Object?>>[];
        for (final entity in dir.listSync(followLinks: false).whereType<File>()) {
          final name = entity.uri.pathSegments.last;
          final copied = await entity.copy('${tmp.path}/$name');
          final bytes = await copied.readAsBytes();
          entries.add({
            'name': name,
            'bytes': bytes.length,
            'sha256': sha256.convert(bytes).toString(),
          });
        }
        await File('${tmp.path}/manifest.json').writeAsString(jsonEncode({
          'role': 'kws',
          'files': entries,
        }));
        final pack = await KwsModelPack.inspect(tmp);
        expect(pack.fileHashes.length, equals(5));
      } finally {
        await tmp.delete(recursive: true);
      }
    });
  });
}
