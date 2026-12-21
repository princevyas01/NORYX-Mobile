import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:noryx_mobile/core/services/model_store.dart';

void main() {
  group('KWS active-pack crash recovery', () {
    late Directory support;
    late Directory root;

    setUp(() async {
      support = await Directory.systemTemp.createTemp('noryx-model-store-');
      root = Directory('${support.path}/models/kws');
      await root.create(recursive: true);
    });

    tearDown(() async {
      if (await support.exists()) await support.delete(recursive: true);
    });

    test('restores the newest structurally valid backup after active pack corruption', () async {
      final active = Directory('${root.path}/active');
      await active.create();
      await File('${active.path}/manifest.json').writeAsString('{broken json');

      final backup = Directory('${root.path}/.active_previous_0000000000000001');
      await _writeValidPack(backup, variant: 'epoch-13-avg-2-chunk-16-left-64');

      final pack = await ModelStore(supportDirectory: support).inspectKwsPack();

      expect(pack, isNotNull);
      expect(p.normalize(pack!.directory), p.normalize(active.absolute.path));
      expect(pack.encoder, endsWith('encoder-epoch-13-avg-2-chunk-16-left-64.onnx'));
      expect(await File(pack.encoder).exists(), isTrue);
      expect(await backup.exists(), isFalse);
      expect(
        root.listSync(followLinks: false).whereType<Directory>().any(
          (item) => item.path.contains('.active_invalid_'),
        ),
        isTrue,
        reason: 'The corrupted prior directory is retained for forensic inspection.',
      );
    });

    test('quarantines a torn active file before restoring a valid backup', () async {
      final activeFile = File('${root.path}/active');
      await activeFile.writeAsString('partial directory replacement');
      final backup = Directory('${root.path}/.active_previous_0000000000000002');
      await _writeValidPack(backup, variant: 'epoch-14-avg-2-chunk-16-left-64');

      final pack = await ModelStore(supportDirectory: support).inspectKwsPack();

      expect(pack, isNotNull);
      expect(pack!.encoder, endsWith('encoder-epoch-14-avg-2-chunk-16-left-64.onnx'));
      expect(await File(activeFile.path).exists(), isFalse);
      expect(await Directory(activeFile.path).exists(), isTrue);
      expect(await backup.exists(), isFalse);
      expect(
        root.listSync(followLinks: false).any(
          (item) => item.path.contains('.active_invalid_'),
        ),
        isTrue,
        reason: 'A non-directory active entry is retained rather than overwritten.',
      );
    });

    test('removes stale previous backups only after active pack verifies', () async {
      final active = Directory('${root.path}/active');
      await _writeValidPack(active, variant: 'epoch-12-avg-2-chunk-16-left-64');
      final stale = Directory('${root.path}/.active_previous_0000000000000001');
      await _writeValidPack(stale, variant: 'epoch-11-avg-2-chunk-16-left-64');

      final pack = await ModelStore(supportDirectory: support).inspectKwsPack();

      expect(pack, isNotNull);
      expect(pack!.encoder, endsWith('encoder-epoch-12-avg-2-chunk-16-left-64.onnx'));
      expect(await stale.exists(), isFalse);
    });

    test('returns null without inventing an installed pack', () async {
      final pack = await ModelStore(supportDirectory: support).inspectKwsPack();
      expect(pack, isNull);
      expect(await Directory('${root.path}/active').exists(), isTrue);
      expect(await File('${root.path}/active/encoder.onnx').exists(), isFalse);
    });

    test('holds the active model-store lock for the lifetime of a KWS runtime lease', () async {
      final active = Directory('${root.path}/active');
      await _writeValidPack(active, variant: 'epoch-15-avg-2-chunk-16-left-64');
      final store = ModelStore(supportDirectory: support);
      final lease = await store.acquireKwsPackLease();

      expect(lease, isNotNull);
      expect(lease!.pack.encoder, endsWith('encoder-epoch-15-avg-2-chunk-16-left-64.onnx'));

      var inspectionCompleted = false;
      final queuedInspection = store.inspectKwsPack().then((pack) {
        inspectionCompleted = true;
        return pack;
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(inspectionCompleted, isFalse,
          reason: 'A reader/importer cannot observe or replace the active directory while sherpa holds native paths.');

      await lease.close();
      await lease.close(); // lease release is idempotent
      final result = await queuedInspection.timeout(const Duration(seconds: 1));
      expect(result, isNotNull);
      expect(inspectionCompleted, isTrue);
    });

    test('releases the model-store queue when no valid pack can be leased', () async {
      final store = ModelStore(supportDirectory: support);
      final lease = await store.acquireKwsPackLease();

      expect(lease, isNull);
      final inspection = await store.inspectKwsPack().timeout(const Duration(seconds: 1));
      expect(inspection, isNull);
    });

    test('serializes concurrent readers and returns one consistent active pack', () async {
      final active = Directory('${root.path}/active');
      await _writeValidPack(active, variant: 'epoch-10-avg-2-chunk-16-left-64');
      final store = ModelStore(supportDirectory: support);

      final results = await Future.wait([
        store.inspectKwsPack(),
        store.inspectKwsPack(),
        store.inspectKwsPack(),
        store.inspectKwsPack(),
      ]);

      expect(results, hasLength(4));
      expect(results.every((item) => item != null), isTrue);
      expect(results.map((item) => item!.encoder).toSet(), hasLength(1));
      expect(await Directory('${root.path}/active').exists(), isTrue);
    });
  });
}

Future<void> _writeValidPack(Directory directory, {required String variant}) async {
  await directory.create(recursive: true);
  final files = <String, List<int>>{
    'encoder-$variant.onnx': [1, 2, 3, 4],
    'decoder-$variant.onnx': [5, 6, 7, 8],
    'joiner-$variant.onnx': [9, 10, 11, 12],
    'tokens.txt': utf8.encode('N 0\nO 1\nR 2\nY 3\nX 4\n'),
    'keywords.txt': utf8.encode('N O R Y X :1.0 #0.25 @NORYX\n'),
  };
  for (final entry in files.entries) {
    await File('${directory.path}/${entry.key}').writeAsBytes(entry.value, flush: true);
  }
  final manifest = {
    'role': 'kws',
    'status': 'imported_not_runtime_verified',
    'files': files.entries.map((entry) => {
      'name': entry.key,
      'bytes': entry.value.length,
      'sha256': sha256.convert(entry.value).toString(),
      'path': entry.key,
    }).toList(),
  };
  await File('${directory.path}/manifest.json').writeAsString(
    const JsonEncoder.withIndent('  ').convert(manifest),
    flush: true,
  );
}
