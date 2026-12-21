import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/models/recommended_model_catalog.dart';
import 'package:noryx_mobile/core/services/model_store.dart';

void main() {
  group('Recommended GGUF catalog', () {
    test('contains real HTTPS Hugging Face GGUF entries', () {
      expect(kRecommendedGgufModels, isNotEmpty);
      for (final model in kRecommendedGgufModels) {
        final uri = Uri.parse(model.downloadUrl);
        expect(uri.scheme, 'https');
        expect(uri.host, 'huggingface.co');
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
      final q30 = kRecommendedGgufModels.firstWhere((m) => m.id == 'qwen2.5-3b-q4km');

      // With ~2.7 GiB free (apps open): 0.5B fits immediately; 1.5B & 3B ask to free RAM.
      expect(q05.fitLabel(totalRamBytes: total, availableRamBytes: busyFree), contains('Ultra-light'));
      expect(q15.fitLabel(totalRamBytes: total, availableRamBytes: busyFree), contains('Needs ~'));
      expect(q30.fitLabel(totalRamBytes: total, availableRamBytes: busyFree), contains('Needs ~'));

      // With ~3.8 GiB free (apps closed): 1.5B shows Best quality fit.
      expect(q15.fitLabel(totalRamBytes: total, availableRamBytes: idleFree), contains('Best quality fit'));
    });
  });

  group('ModelStore.downloadGgufFromUrl safety checks', () {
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
    });
  });
}
