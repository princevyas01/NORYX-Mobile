import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/models/noryx_state.dart';
import 'package:noryx_mobile/core/models/recommended_model_catalog.dart';
import 'package:noryx_mobile/core/services/model_store.dart';

void main() {
  group('Recommended GGUF catalog', () {
    test('contains real HTTPS Hugging Face + ModelScope GGUF entries', () {
      expect(kRecommendedGgufModels, isNotEmpty);
      for (final model in kRecommendedGgufModels) {
        for (final rawUrl in model.allUrls) {
          final uri = Uri.parse(rawUrl);
          expect(uri.scheme, 'https');
          expect(uri.host, anyOf('huggingface.co', 'modelscope.cn'));
        }
        expect(model.fileName.toLowerCase().endsWith('.gguf'), isTrue);
        expect(model.approxSizeBytes, greaterThan(0));
        expect(model.estimatedPeakRamBytes, greaterThan(0));
      }
    });

    test('computes accurate fit badges for realme RMX3853 (~7.1 GiB RAM)', () {
      final total = (7.13 * 1024 * 1024 * 1024).round();
      final busyFree = (2.69 * 1024 * 1024 * 1024).round();
      final idleFree = (3.80 * 1024 * 1024 * 1024).round();

      final q05 = kRecommendedGgufModels.firstWhere((m) => m.id == 'qwen2.5-0.5b-q4km');
      final q15 = kRecommendedGgufModels.firstWhere((m) => m.id == 'qwen2.5-1.5b-q4km');

      expect(q05.fitLabel(totalRamBytes: total, availableRamBytes: busyFree), contains('Ultra-light'));
      expect(q15.fitLabel(totalRamBytes: total, availableRamBytes: busyFree), contains('Needs ~'));
      expect(q15.fitLabel(totalRamBytes: total, availableRamBytes: idleFree), contains('Best quality fit'));
    });
  });

  group('All-role model catalog (KWS/VAD/ASR/TTS/Speaker)', () {
    test('covers every non-LLM role with verified HTTPS GitHub URLs and SHA-256 digests', () {
      for (final role in [
        ModelRole.kws,
        ModelRole.vad,
        ModelRole.asr,
        ModelRole.tts,
        ModelRole.speaker,
      ]) {
        final entries = catalogEntriesForRole(role);
        expect(entries, isNotEmpty, reason: 'Missing catalog entries for ${role.name}');
        for (final entry in entries) {
          final uri = Uri.parse(entry.downloadUrl);
          expect(uri.scheme, 'https');
          expect(uri.host, 'github.com');
          expect(entry.expectedSha256, isNotNull);
          expect(RegExp(r'^[a-f0-9]{64}$').hasMatch(entry.expectedSha256!), isTrue);
          expect(entry.approxSizeBytes, greaterThan(0));
          expect(ModelStore.safeModelFileName(entry.fileName), equals(entry.fileName));
        }
      }
    });
  });

  group('ModelStore download & archive extraction safety checks', () {
    test('rejects insecure HTTP and non-GGUF filenames before network access', () async {
      final temp = await Directory.systemTemp.createTemp('noryx-dl-test-');
      addTearDown(() => temp.delete(recursive: true));
      final store = ModelStore(supportDirectory: temp);

      await expectLater(
        () => store.downloadGgufFromUrl(
          url: 'http://example.com/model.gguf',
          fileName: 'model.gguf',
        ),
        throwsArgumentError,
      );
      await expectLater(
        () => store.downloadGgufFromUrl(
          url: 'https://example.com/model.bin',
          fileName: 'model.bin',
        ),
        throwsArgumentError,
      );
      await expectLater(
        () => store.downloadGgufFromUrl(
          url: 'https://huggingface.co/model.gguf',
          fallbackUrls: ['http://insecure.example/model.gguf'],
          fileName: 'model.gguf',
        ),
        throwsArgumentError,
      );
    });

    test('safely extracts allowed files from tar.bz2 and strips top-level folder', () async {
      final temp = await Directory.systemTemp.createTemp('noryx-tar-test-');
      addTearDown(() => temp.delete(recursive: true));

      final archive = Archive()
        ..addFile(ArchiveFile('pkg/keep.txt', 5, utf8.encode('hello')))
        ..addFile(ArchiveFile('pkg/skip.bin', 4, [1, 2, 3, 4]))
        ..addFile(ArchiveFile('pkg/espeak-ng-data/en/dict', 2, [65, 66]));
      final tarBytes = TarEncoder().encode(archive);
      final bz2Bytes = BZip2Encoder().encode(tarBytes);
      final archiveFile = File('${temp.path}/pack.tar.bz2');
      await archiveFile.writeAsBytes(bz2Bytes, flush: true);

      final outDir = Directory('${temp.path}/out');
      await outDir.create();
      final extracted = await ModelStore.extractTarBz2Safely(
        archivePath: archiveFile.path,
        destinationDir: outDir.path,
        allowedLeafNames: ['keep.txt'],
        allowedIncludeDirs: ['espeak-ng-data'],
      );

      expect(extracted, containsAll(['keep.txt', 'espeak-ng-data/en/dict']));
      expect(extracted, isNot(contains('skip.bin')));
      expect(await File('${outDir.path}/keep.txt').readAsString(), 'hello');
      expect(await File('${outDir.path}/skip.bin').exists(), isFalse);
    });

    test('rejects tar.bz2 archives containing path traversal entries', () async {
      final temp = await Directory.systemTemp.createTemp('noryx-tar-bad-');
      addTearDown(() => temp.delete(recursive: true));

      final archive = Archive()
        ..addFile(ArchiveFile('pkg/../../evil.txt', 4, utf8.encode('nope')));
      final archiveFile = File('${temp.path}/evil.tar.bz2');
      await archiveFile.writeAsBytes(BZip2Encoder().encode(TarEncoder().encode(archive)), flush: true);

      final outDir = Directory('${temp.path}/out');
      await outDir.create();
      await expectLater(
        () => ModelStore.extractTarBz2Safely(
          archivePath: archiveFile.path,
          destinationDir: outDir.path,
        ),
        throwsFormatException,
      );
    });
  });
}
