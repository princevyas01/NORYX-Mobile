import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/models/gguf_metadata.dart';
import 'package:noryx_mobile/core/models/local_runtime_policy.dart';
import 'package:noryx_mobile/core/models/noryx_state.dart';
import 'package:noryx_mobile/core/services/gguf_inspector.dart';
import 'package:noryx_mobile/core/services/local_runtime_preferences.dart';

void main() {
  group('GGUF header inspection', () {
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('noryx-gguf-test-');
    });

    tearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    test('extracts model identity and architecture parameters without reading tensors', () async {
      final file = File('${temp.path}/fixture.gguf');
      await file.writeAsBytes(_ggufFixture(includeDeclaredIdentity: true));

      final model = await GgufInspector.inspect(file);

      expect(model.version, 3);
      expect(model.tensorCount, 2);
      expect(model.architecture, 'llama');
      expect(model.name, 'NORYX fixture');
      expect(model.fileType, 15);
      expect(model.quantizationLabel, 'Q4_K_M');
      expect(model.declaredLicense, 'Apache-2.0');
      expect(model.licenseName, 'Apache License 2.0');
      expect(model.repositoryUrl, 'https://example.invalid/model');
      expect(model.blockCount, 24);
      expect(model.embeddingLength, 2048);
      expect(model.attentionHeadCount, 16);
      expect(model.attentionHeadCountKv, 4);
      expect(model.contextLength, 4096);
      expect(model.headDimension, 128);
      expect(model.estimateKvCacheBytes(2048), 2048 * 24 * 4 * 128 * 4);
    });

    test('maps general.file_type using the GGUF dominant tensor-type enumeration', () {
      const expected = <int, String>{
        0: 'F32',
        1: 'F16',
        2: 'Q4_0',
        3: 'Q4_1',
        4: 'Q4_1_SOME_F16',
        5: 'Q4_2 (legacy/unsupported)',
        6: 'Q4_3 (legacy/unsupported)',
        7: 'Q8_0',
        8: 'Q5_0',
        9: 'Q5_1',
        10: 'Q2_K',
        11: 'Q3_K_S',
        12: 'Q3_K_M',
        13: 'Q3_K_L',
        14: 'Q4_K_S',
        15: 'Q4_K_M',
        16: 'Q5_K_S',
        17: 'Q5_K_M',
        18: 'Q6_K',
      };
      for (final entry in expected.entries) {
        final model = GgufMetadata(
          version: 3,
          tensorCount: 1,
          metadataCount: 1,
          fileBytes: 1024,
          architecture: 'llama',
          name: 'quantization fixture',
          fileType: entry.key,
          blockCount: null,
          embeddingLength: null,
          attentionHeadCount: null,
          attentionHeadCountKv: null,
          attentionKeyLength: null,
          attentionValueLength: null,
          contextLength: null,
        );
        expect(model.quantizationLabel, entry.value, reason: 'general.file_type=${entry.key}');
      }
      final unrecognized = GgufMetadata(
        version: 3,
        tensorCount: 1,
        metadataCount: 1,
        fileBytes: 1024,
        architecture: 'llama',
        name: 'future quantization fixture',
        fileType: 999,
        blockCount: null,
        embeddingLength: null,
        attentionHeadCount: null,
        attentionHeadCountKv: null,
        attentionKeyLength: null,
        attentionValueLength: null,
        contextLength: null,
      );
      expect(unrecognized.quantizationLabel, 'GGUF file type 999');
    });

    test('parses author-declared model identity and license fields as unverified metadata', () async {
      final file = File('${temp.path}/license.gguf');
      await file.writeAsBytes(_ggufFixture(includeDeclaredIdentity: true));
      final inspected = await GgufInspector.inspect(file);
      expect(inspected.modelVersion, '1.2.0');
      expect(inspected.author, 'Example Author');
      expect(inspected.organization, 'Example Lab');
      expect(inspected.declaredLicense, 'Apache-2.0');
      expect(inspected.licenseLink, 'https://example.invalid/LICENSE');
      expect(inspected.homepageUrl, 'https://example.invalid/home');
    });

    test('allows valid metadata-only GGUF with zero tensors for inspection', () async {
      final file = File('${temp.path}/vocab-only.gguf');
      await file.writeAsBytes(_ggufFixture(tensorCount: 0));
      final inspected = await GgufInspector.inspect(file);
      expect(inspected.tensorCount, 0);
      expect(inspected.architecture, 'llama');
    });

    test('honours explicit key and value dimensions when estimating KV cache', () async {
      final file = File('${temp.path}/kv-dimensions.gguf');
      await file.writeAsBytes(_ggufFixture(includeExplicitKvDimensions: true));
      final inspected = await GgufInspector.inspect(file);
      expect(inspected.attentionKeyLength, 96);
      expect(inspected.attentionValueLength, 80);
      expect(inspected.estimateKvCacheBytes(1024), 1024 * 24 * 4 * (96 + 80) * 2);
    });

    test('skips large tokenizer string arrays safely', () async {
      final file = File('${temp.path}/array.gguf');
      final bytes = _ggufFixture(includeTokenizerArray: true);
      await file.writeAsBytes(bytes);

      final model = await GgufInspector.inspect(file);
      expect(model.architecture, 'llama');
    });

    test('rejects non-GGUF files', () async {
      final file = File('${temp.path}/invalid.gguf');
      await file.writeAsBytes(List<int>.filled(32, 0));
      await expectLater(GgufInspector.inspect(file), throwsFormatException);
    });

    test('rejects unsupported versions and unreasonable metadata counts', () async {
      final badVersion = File('${temp.path}/version.gguf');
      await badVersion.writeAsBytes(_header(version: 99));
      await expectLater(GgufInspector.inspect(badVersion), throwsFormatException);

      final badCount = File('${temp.path}/count.gguf');
      await badCount.writeAsBytes(_header(metadataCount: 100001));
      await expectLater(GgufInspector.inspect(badCount), throwsFormatException);
    });

    test('rejects uint64 fields whose high bit exceeds the supported signed range', () async {
      final badMetadataCount = File('${temp.path}/uint64-metadata-count.gguf');
      await badMetadataCount.writeAsBytes([
        0x47, 0x47, 0x55, 0x46,
        ..._u32(3),
        ..._u64(1),
        ...List<int>.filled(8, 0xff),
      ]);
      await expectLater(GgufInspector.inspect(badMetadataCount), throwsFormatException);

      final badTensorCount = File('${temp.path}/uint64-tensor-count.gguf');
      await badTensorCount.writeAsBytes([
        0x47, 0x47, 0x55, 0x46,
        ..._u32(3),
        ...List<int>.filled(8, 0xff),
        ..._u64(0),
      ]);
      await expectLater(GgufInspector.inspect(badTensorCount), throwsFormatException);
    });

    test('rejects high-bit uint64 scalar metadata rather than retaining a negative dimension', () async {
      final file = File('${temp.path}/uint64-scalar.gguf');
      await file.writeAsBytes([
        ..._header(tensorCount: 1, metadataCount: 1),
        ..._string('llama.block_count'),
        ..._u32(10),
        ...List<int>.filled(8, 0xff),
      ]);
      await expectLater(GgufInspector.inspect(file), throwsFormatException);
    });

    test('rejects a non-canonical architecture identifier', () async {
      final file = File('${temp.path}/bad-architecture.gguf');
      await file.writeAsBytes([
        ..._header(tensorCount: 1, metadataCount: 1),
        ..._stringValue('general.architecture', 'LLaMA-v2'),
      ]);
      await expectLater(GgufInspector.inspect(file), throwsFormatException);
    });

    test('rejects general.file_type encoded with the wrong scalar type', () async {
      final file = File('${temp.path}/bad-file-type.gguf');
      await file.writeAsBytes([
        ..._header(tensorCount: 1, metadataCount: 1),
        ..._stringValue('general.file_type', 'Q4_K_M'),
      ]);
      await expectLater(GgufInspector.inspect(file), throwsFormatException);
    });

    test('rejects truncated metadata and out-of-file string lengths', () async {
      final truncated = File('${temp.path}/truncated.gguf');
      await truncated.writeAsBytes([
        ..._header(tensorCount: 1, metadataCount: 1),
        ..._string('general.name'),
        ..._u32(8),
        ..._u64(100000),
      ]);
      await expectLater(GgufInspector.inspect(truncated), throwsFormatException);
    });

    test('rejects malformed boolean array values even when not captured', () async {
      final file = File('${temp.path}/invalid-bool-array.gguf');
      await file.writeAsBytes([
        ..._header(tensorCount: 1, metadataCount: 1),
        ..._string('custom.flags'),
        ..._u32(9),
        ..._u32(7),
        ..._u64(2),
        0, 2,
      ]);
      await expectLater(GgufInspector.inspect(file), throwsFormatException);
    });

    test('rejects non-canonical boolean metadata values', () async {
      final file = File('${temp.path}/invalid-boolean.gguf');
      await file.writeAsBytes([
        ..._header(tensorCount: 1, metadataCount: 1),
        ..._string('custom.enabled'),
        ..._u32(7),
        2,
      ]);
      await expectLater(GgufInspector.inspect(file), throwsFormatException);
    });

    test('rejects duplicate metadata keys', () async {
      final file = File('${temp.path}/duplicate.gguf');
      final duplicate = [
        ..._header(tensorCount: 1, metadataCount: 2),
        ..._stringValue('general.architecture', 'llama'),
        ..._stringValue('general.architecture', 'mistral'),
      ];
      await file.writeAsBytes(duplicate);
      await expectLater(GgufInspector.inspect(file), throwsFormatException);
    });

    test('rejects null bytes in metadata keys', () async {
      final file = File('${temp.path}/null-key.gguf');
      await file.writeAsBytes([
        ..._header(tensorCount: 1, metadataCount: 1),
        ..._string('custom\u0000invalid'),
        ..._u32(4),
        ..._u32(1),
      ]);
      await expectLater(GgufInspector.inspect(file), throwsFormatException);
    });

    test('rejects oversized captured identity strings before allocating UI metadata', () async {
      final file = File('${temp.path}/oversized-name.gguf');
      final oversized = List<String>.filled(4097, 'n').join();
      await file.writeAsBytes([
        ..._header(tensorCount: 1, metadataCount: 1),
        ..._string('general.name'),
        ..._u32(8),
        ..._string(oversized),
      ]);
      await expectLater(GgufInspector.inspect(file), throwsFormatException);
    });

    test('rejects oversized metadata keys', () async {
      final file = File('${temp.path}/oversized-key.gguf');
      await file.writeAsBytes([
        ..._header(tensorCount: 1, metadataCount: 1),
        ..._string(List<String>.filled(1025, 'k').join()),
        ..._u32(4),
        ..._u32(1),
      ]);
      await expectLater(GgufInspector.inspect(file), throwsFormatException);
    });

    test('rejects captured metadata with the wrong GGUF value type', () async {
      final file = File('${temp.path}/wrong-architecture-type.gguf');
      await file.writeAsBytes([
        ..._header(tensorCount: 1, metadataCount: 1),
        ..._uintValue('general.architecture', 3),
      ]);
      await expectLater(GgufInspector.inspect(file), throwsFormatException);
    });

    test('rejects architecture dimensions encoded as non-integer GGUF metadata', () async {
      final file = File('${temp.path}/wrong-head-count-type.gguf');
      await file.writeAsBytes([
        ..._header(tensorCount: 1, metadataCount: 2),
        ..._stringValue('general.architecture', 'llama'),
        ..._stringValue('llama.attention.head_count', '16'),
      ]);
      await expectLater(GgufInspector.inspect(file), throwsFormatException);
    });

    test('rejects metadata arrays whose declared elements exceed the file boundary', () async {
      final file = File('${temp.path}/truncated-array.gguf');
      await file.writeAsBytes([
        ..._header(tensorCount: 1, metadataCount: 1),
        ..._string('custom.values'),
        ..._u32(9),
        ..._u32(4),
        ..._u64(4),
        ..._u32(1),
      ]);
      await expectLater(GgufInspector.inspect(file), throwsFormatException);
    });

    test('rejects metadata that would cross the bounded header inspection window', () async {
      final file = File('${temp.path}/oversized-header.gguf');
      final output = await file.open(mode: FileMode.write);
      try {
        await output.writeFrom([
          ..._header(tensorCount: 1, metadataCount: 1),
          ..._string('test.large_array'),
          ..._u32(9),
          ..._u32(0),
          ..._u64(70 * 1024 * 1024),
        ]);
        // Create a sparse file large enough for the declared array. The parser
        // must reject its metadata span before trying to read or allocate it.
        await output.setPosition(80 * 1024 * 1024);
        await output.writeByte(0);
      } finally {
        await output.close();
      }
      await expectLater(GgufInspector.inspect(file), throwsFormatException);
    });
  });

  group('Local runtime admission policy', () {
    final model = GgufMetadata(
      version: 3,
      tensorCount: 1000,
      metadataCount: 10,
      fileBytes: 2 * bytesPerGiB,
      architecture: 'llama',
      name: 'Test model',
      fileType: 15,
      blockCount: 24,
      embeddingLength: 2048,
      attentionHeadCount: 16,
      attentionHeadCountKv: 4,
      attentionKeyLength: null,
      attentionValueLength: null,
      contextLength: 4096,
    );

    test('admits a model only when the memory reserve and working estimate fit', () {
      final result = LocalRuntimePolicy.assess(
        device: _device(availableRam: 6 * bytesPerGiB),
        metadata: model,
        contextSize: 2048,
      );
      expect(result.accepted, isTrue);
      expect(result.requiredSystemReserveBytes, greaterThanOrEqualTo(1280 * bytesPerMiB));
      expect(result.estimatedKvCacheBytes, model.estimateKvCacheBytes(2048));
    });

    test('rejects inconsistent Android available-memory and kernel-accessible system-RAM readings', () {
      final result = LocalRuntimePolicy.assess(
        device: _device(availableRam: 9 * bytesPerGiB),
        metadata: model,
        contextSize: 2048,
      );
      expect(result.accepted, isFalse);
      expect(result.reason, contains('greater than Android-reported kernel-accessible system RAM'));
    });

    test('blocks loading when Android reports low memory', () {
      final result = LocalRuntimePolicy.assess(
        device: _device(availableRam: 6 * bytesPerGiB, lowMemory: true),
        metadata: model,
        contextSize: 2048,
      );
      expect(result.accepted, isFalse);
      expect(result.reason, contains('low-memory'));
    });

    test('blocks unsupported ABI and severe thermal conditions', () {
      final unsupported = LocalRuntimePolicy.assess(
        device: _device(availableRam: 6 * bytesPerGiB, abis: ['armeabi-v7a']),
        metadata: model,
        contextSize: 2048,
      );
      expect(unsupported.accepted, isFalse);
      expect(unsupported.reason, contains('arm64-v8a'));

      final hot = LocalRuntimePolicy.assess(
        device: _device(availableRam: 6 * bytesPerGiB, thermal: 'severe'),
        metadata: model,
        contextSize: 2048,
      );
      expect(hot.accepted, isFalse);
      expect(hot.reason, contains('thermally constrained'));
    });

    test('rejects a 32-bit app process even when the handset advertises arm64 support', () {
      final result = LocalRuntimePolicy.assess(
        device: _device(availableRam: 6 * bytesPerGiB, is64BitProcess: false),
        metadata: model,
        contextSize: 2048,
      );
      expect(result.accepted, isFalse);
      expect(result.reason, contains('actual 64-bit Android app process'));
    });

    test('fails closed when memory readings are unavailable', () {
      final result = LocalRuntimePolicy.assess(
        device: _device(availableRam: 0, totalRam: 0),
        metadata: model,
        contextSize: 2048,
      );
      expect(result.accepted, isFalse);
      expect(result.reason, contains('trustworthy'));
    });

    test('fails closed on missing, negative or impossible Android memory thresholds', () {
      DeviceSnapshot invalidSnapshot(int threshold) => DeviceSnapshot(
        model: 'RMX test', manufacturer: 'realme', androidVersion: '16', socModel: 'test SoC',
        cpuCores: 8, apiLevel: 36, supportedAbis: const ['arm64-v8a'],
        totalRamBytes: 8 * bytesPerGiB, availableRamBytes: 6 * bytesPerGiB,
        freeStorageBytes: 20 * bytesPerGiB, batteryPercent: 70, thermalStatus: 'none',
        lowMemory: false, memoryThresholdBytes: threshold, is64BitProcess: true,
      );
      for (final threshold in [-1, 0, 9 * bytesPerGiB]) {
        final result = LocalRuntimePolicy.assess(
          device: invalidSnapshot(threshold), metadata: model, contextSize: 2048,
        );
        expect(result.accepted, isFalse, reason: 'threshold=$threshold');
        expect(result.reason, contains(threshold > 8 * bytesPerGiB ? 'greater than Android-reported kernel-accessible system RAM' : 'memory-threshold'));
      }
    });

    test('thread policy leaves one core free and caps moderate thermal state', () {
      final cool = _device(availableRam: 4 * bytesPerGiB, cores: 8);
      final warm = _device(availableRam: 4 * bytesPerGiB, cores: 8, thermal: 'moderate');
      expect(LocalRuntimePolicy.recommendedThreads(cool), 4);
      expect(LocalRuntimePolicy.recommendedThreads(warm), 2);
      expect(LocalRuntimePolicy.recommendedThreads(cool, configured: 2), 2);
    });

    test('moderate thermal state warns without pretending severe throttling is active', () {
      final result = LocalRuntimePolicy.assess(
        device: _device(availableRam: 6 * bytesPerGiB, thermal: 'moderate'),
        metadata: model,
        contextSize: 2048,
      );
      expect(result.accepted, isTrue);
      expect(result.warnings.any((warning) => warning.contains('Moderate thermal state')), isTrue);
    });

    test('blocks vocabulary-only GGUF files from LLM runtime admission', () {
      final vocabOnly = GgufMetadata(
        version: 3, tensorCount: 0, metadataCount: 8, fileBytes: 64 * bytesPerMiB,
        architecture: 'llama', name: 'vocab-only', fileType: 15,
        blockCount: 24, embeddingLength: 2048, attentionHeadCount: 16,
        attentionHeadCountKv: 4, attentionKeyLength: null, attentionValueLength: null,
        contextLength: 4096,
      );
      final result = LocalRuntimePolicy.assess(
        device: _device(availableRam: 6 * bytesPerGiB), metadata: vocabOnly, contextSize: 1024,
      );
      expect(result.accepted, isFalse);
      expect(result.reason, contains('contains no tensors'));
    });

    test('blocks loading when attention metadata is insufficient for KV estimation', () {
      final incomplete = GgufMetadata(
        version: 3,
        tensorCount: 10,
        metadataCount: 2,
        fileBytes: 128 * bytesPerMiB,
        architecture: 'unknown_arch',
        name: 'Unknown architecture',
        fileType: 15,
        blockCount: null,
        embeddingLength: null,
        attentionHeadCount: null,
        attentionHeadCountKv: null,
        attentionKeyLength: null,
        attentionValueLength: null,
        contextLength: 2048,
      );
      final result = LocalRuntimePolicy.assess(
        device: _device(availableRam: 6 * bytesPerGiB),
        metadata: incomplete,
        contextSize: 1024,
      );
      expect(result.accepted, isFalse);
      expect(result.reason, contains('KV cache safely'));
    });

    test('blocks loading when model context length is not declared', () {
      final missingContext = GgufMetadata(
        version: 3, tensorCount: 100, metadataCount: 8, fileBytes: 256 * bytesPerMiB,
        architecture: 'llama', name: 'missing context', fileType: 15,
        blockCount: 24, embeddingLength: 2048, attentionHeadCount: 16,
        attentionHeadCountKv: 4, attentionKeyLength: null, attentionValueLength: null, contextLength: null,
      );
      final result = LocalRuntimePolicy.assess(
        device: _device(availableRam: 6 * bytesPerGiB),
        metadata: missingContext, contextSize: 2048,
      );
      expect(result.accepted, isFalse);
      expect(result.reason, contains('does not declare a supported context length'));
    });

    test('rejects overflowing or internally inconsistent attention dimensions', () {
      final overflowing = GgufMetadata(
        version: 3, tensorCount: 100, metadataCount: 8, fileBytes: 256 * bytesPerMiB,
        architecture: 'llama', name: 'overflowing', fileType: 15,
        blockCount: 0xFFFFFFFF, embeddingLength: 2048, attentionHeadCount: 16,
        attentionHeadCountKv: 4, attentionKeyLength: 0xFFFFFFFF,
        attentionValueLength: 0xFFFFFFFF, contextLength: 4096,
      );
      expect(overflowing.estimateKvCacheBytes(4096), isNull);
      final inconsistent = GgufMetadata(
        version: 3, tensorCount: 100, metadataCount: 8, fileBytes: 256 * bytesPerMiB,
        architecture: 'llama', name: 'bad gqa', fileType: 15,
        blockCount: 24, embeddingLength: 2048, attentionHeadCount: 16,
        attentionHeadCountKv: 6, attentionKeyLength: 128, attentionValueLength: 128, contextLength: 4096,
      );
      expect(inconsistent.estimateKvCacheBytes(2048), isNull);
    });

    test('blocks a context larger than the model metadata context length', () {
      final result = LocalRuntimePolicy.assess(
        device: _device(availableRam: 6 * bytesPerGiB),
        metadata: model,
        contextSize: 8192,
      );
      expect(result.accepted, isFalse);
      expect(result.reason, contains('exceeds the model metadata context limit'));
    });

    test('live guard stops at low-memory, severe thermal and RAM floor conditions', () {
      expect(
        LocalRuntimePolicy.liveInterruptionReason(_device(availableRam: 3 * bytesPerGiB, lowMemory: true)),
        contains('low-memory'),
      );
      expect(
        LocalRuntimePolicy.liveInterruptionReason(_device(availableRam: 3 * bytesPerGiB, thermal: 'critical')),
        contains('thermal'),
      );
      expect(
        LocalRuntimePolicy.liveInterruptionReason(_device(availableRam: 512 * bytesPerMiB)),
        contains('system reserve'),
      );
      expect(
        LocalRuntimePolicy.liveInterruptionReason(_device(availableRam: bytesPerGiB)),
        contains('system reserve'),
      );
      expect(
        LocalRuntimePolicy.liveInterruptionReason(_device(availableRam: 0)),
        contains('unavailable'),
      );
      expect(
        LocalRuntimePolicy.liveInterruptionReason(_device(availableRam: 3 * bytesPerGiB, threshold: 0)),
        contains('threshold'),
      );
      expect(
        LocalRuntimePolicy.liveInterruptionReason(_device(availableRam: 9 * bytesPerGiB)),
        contains('inconsistent'),
      );
      expect(
        LocalRuntimePolicy.liveInterruptionReason(_device(availableRam: 3 * bytesPerGiB, threshold: 9 * bytesPerGiB)),
        contains('inconsistent'),
      );
      expect(LocalRuntimePolicy.liveInterruptionReason(_device(availableRam: 3 * bytesPerGiB)), isNull);
    });
  });

  group('Runtime configuration validation', () {
    test('clamps unsupported stored settings to safe defaults', () {
      final config = const LocalRuntimeConfig(
        contextSize: 99999,
        threadCount: 50,
        maxTokens: 9999,
      ).validated();
      expect(config.contextSize, 2048);
      expect(config.threadCount, 0);
      expect(config.maxTokens, 128);
      expect(config.gpuMode, GpuMode.cpuOnly);
    });

    test('keeps response-token budget below half of the context window', () {
      final config = const LocalRuntimeConfig(contextSize: 512, maxTokens: 512).validated();
      expect(config.contextSize, 512);
      expect(config.maxTokens, 128);
    });

    test('forces an unverified automatic Vulkan preference back to CPU-only', () {
      final config = const LocalRuntimeConfig(gpuMode: GpuMode.automatic).validated();
      expect(config.gpuMode, GpuMode.cpuOnly);
    });

    test('retains valid CPU-only user choice', () {
      final config = const LocalRuntimeConfig(
        contextSize: 1024,
        threadCount: 2,
        maxTokens: 256,
        gpuMode: GpuMode.cpuOnly,
      ).validated();
      expect(config.contextSize, 1024);
      expect(config.threadCount, 2);
      expect(config.maxTokens, 256);
      expect(config.gpuMode, GpuMode.cpuOnly);
    });
  });
}

DeviceSnapshot _device({
  required int availableRam,
  int totalRam = 8 * bytesPerGiB,
  int cores = 8,
  bool lowMemory = false,
  String? thermal = 'none',
  List<String> abis = const ['arm64-v8a'],
  int threshold = 512 * bytesPerMiB,
  bool is64BitProcess = true,
}) =>
    DeviceSnapshot(
      model: 'RMX test',
      manufacturer: 'realme',
      androidVersion: '16',
      socModel: 'test SoC',
      cpuCores: cores,
      apiLevel: 36,
      supportedAbis: abis,
      totalRamBytes: totalRam,
      availableRamBytes: availableRam,
      freeStorageBytes: 20 * bytesPerGiB,
      batteryPercent: 70,
      thermalStatus: thermal,
      lowMemory: lowMemory,
      memoryThresholdBytes: threshold,
      is64BitProcess: is64BitProcess,
    );

List<int> _ggufFixture({bool includeTokenizerArray = false, bool includeExplicitKvDimensions = false, bool includeDeclaredIdentity = false, int tensorCount = 2}) {
  final entries = <List<int>>[
    _stringValue('general.architecture', 'llama'),
    _stringValue('general.name', 'NORYX fixture'),
    _uintValue('general.file_type', 15),
    _uintValue('llama.block_count', 24),
    _uintValue('llama.embedding_length', 2048),
    _uintValue('llama.attention.head_count', 16),
    _uintValue('llama.attention.head_count_kv', 4),
    _uintValue('llama.context_length', 4096),
  ];
  if (includeDeclaredIdentity) {
    entries.addAll([
      _stringValue('general.version', '1.2.0'),
      _stringValue('general.author', 'Example Author'),
      _stringValue('general.organization', 'Example Lab'),
      _stringValue('general.license', 'Apache-2.0'),
      _stringValue('general.license.name', 'Apache License 2.0'),
      _stringValue('general.license.link', 'https://example.invalid/LICENSE'),
      _stringValue('general.repo_url', 'https://example.invalid/model'),
      _stringValue('general.url', 'https://example.invalid/home'),
    ]);
  }
  if (includeExplicitKvDimensions) {
    entries.add(_uintValue('llama.attention.key_length', 96));
    entries.add(_uintValue('llama.attention.value_length', 80));
  }
  if (includeTokenizerArray) {
    entries.add([
      ..._string('tokenizer.ggml.tokens'),
      ..._u32(9),
      ..._u32(8),
      ..._u64(2),
      ..._string('token-a'),
      ..._string('token-b'),
    ]);
  }
  return [
    0x47, 0x47, 0x55, 0x46,
    ..._u32(3),
    ..._u64(tensorCount),
    ..._u64(entries.length),
    ...entries.expand((entry) => entry),
    ...List<int>.filled(32, 0), // ignored tensor descriptor/data test tail
  ];
}

List<int> _header({int version = 3, int tensorCount = 1, int metadataCount = 0}) => [
      0x47, 0x47, 0x55, 0x46,
      ..._u32(version),
      ..._u64(tensorCount),
      ..._u64(metadataCount),
    ];

List<int> _stringValue(String key, String value) => [
      ..._string(key),
      ..._u32(8),
      ..._string(value),
    ];

List<int> _uintValue(String key, int value) => [
      ..._string(key),
      ..._u32(4),
      ..._u32(value),
    ];

List<int> _string(String value) {
  final bytes = value.codeUnits;
  return [..._u64(bytes.length), ...bytes];
}

List<int> _u32(int value) {
  final data = ByteData(4)..setUint32(0, value, Endian.little);
  return data.buffer.asUint8List().toList();
}

List<int> _u64(int value) {
  final data = ByteData(8)..setUint64(0, value, Endian.little);
  return data.buffer.asUint8List().toList();
}
