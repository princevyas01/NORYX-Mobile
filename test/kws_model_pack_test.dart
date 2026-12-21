import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/models/kws_model_pack.dart';

void main() {
  group('KWS model pack validation', () {
    late Directory temp;
    late Directory pack;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('noryx-kws-test-');
      pack = Directory('${temp.path}/kws');
      await pack.create();
      await _writePack(pack);
    });

    tearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    test('accepts a complete imported pack with matching manifest hashes', () async {
      final value = await KwsModelPack.inspect(pack);
      expect(value.encoder, endsWith('encoder-epoch-13-avg-2-chunk-16-left-64.onnx'));
      expect(value.decoder, endsWith('decoder-epoch-13-avg-2-chunk-16-left-64.onnx'));
      expect(value.joiner, endsWith('joiner-epoch-13-avg-2-chunk-16-left-64.onnx'));
      expect(value.fileHashes, hasLength(5));
      expect(value.totalBytes, 9 + utf8.encode('N 0\nO 1\nR 2\nY 3\nX 4\n').length +
          utf8.encode('N O R Y X :1.0 #0.25 @NORYX\n').length);
    });


    test('accepts matching chunk-16 files when encoder and joiner are INT8', () async {
      final int8Pack = Directory('${temp.path}/int8-mixed-precision');
      await int8Pack.create();
      await _writePack(
        int8Pack,
        encoderName: 'encoder-epoch-13-avg-2-chunk-16-left-64.int8.onnx',
        decoderName: 'decoder-epoch-13-avg-2-chunk-16-left-64.onnx',
        joinerName: 'joiner-epoch-13-avg-2-chunk-16-left-64.int8.onnx',
      );
      final value = await KwsModelPack.inspect(int8Pack);
      expect(value.encoder, endsWith('.int8.onnx'));
      expect(value.decoder, endsWith('left-64.onnx'));
      expect(value.joiner, endsWith('.int8.onnx'));
    });

    test('rejects encoder/decoder/joiner from different checkpoint or chunk variants', () async {
      final mixedPack = Directory('${temp.path}/mixed-variants');
      await mixedPack.create();
      await _writePack(
        mixedPack,
        encoderName: 'encoder-epoch-13-avg-2-chunk-8-left-64.int8.onnx',
        decoderName: 'decoder-epoch-13-avg-2-chunk-16-left-64.onnx',
        joinerName: 'joiner-epoch-13-avg-2-chunk-8-left-64.int8.onnx',
      );
      await expectLater(KwsModelPack.inspect(mixedPack), throwsFormatException);
    });

    test('rejects generic or malformed Zipformer2 model variants', () async {
      final generic = Directory('${temp.path}/generic-variant');
      await generic.create();
      await _writePack(
        generic,
        encoderName: 'encoder-test.onnx',
        decoderName: 'decoder-test.onnx',
        joinerName: 'joiner-test.onnx',
      );
      await expectLater(KwsModelPack.inspect(generic), throwsFormatException);

      final unsupportedChunk = Directory('${temp.path}/unsupported-chunk');
      await unsupportedChunk.create();
      await _writePack(
        unsupportedChunk,
        encoderName: 'encoder-epoch-13-avg-2-chunk-32-left-64.onnx',
        decoderName: 'decoder-epoch-13-avg-2-chunk-32-left-64.onnx',
        joinerName: 'joiner-epoch-13-avg-2-chunk-32-left-64.onnx',
      );
      await expectLater(KwsModelPack.inspect(unsupportedChunk), throwsFormatException);

      final incomplete = Directory('${temp.path}/incomplete-variant');
      await incomplete.create();
      await _writePack(
        incomplete,
        encoderName: 'encoder-epoch-13-avg-2-chunk-16.onnx',
        decoderName: 'decoder-epoch-13-avg-2-chunk-16.onnx',
        joinerName: 'joiner-epoch-13-avg-2-chunk-16.onnx',
      );
      await expectLater(KwsModelPack.inspect(incomplete), throwsFormatException);
    });

    test('requires exactly one encoder, decoder, joiner and two exact text filenames', () {
      expect(
        () => KwsModelPack.validateSelectedFileNames([
          'encoder-epoch-13-avg-2-chunk-16-left-64.onnx', 'decoder-epoch-13-avg-2-chunk-16-left-64.onnx', 'joiner-epoch-13-avg-2-chunk-16-left-64.onnx', 'tokens.txt', 'keywords.txt',
        ]),
        returnsNormally,
      );
      expect(
        () => KwsModelPack.validateSelectedFileNames([
          'encoder-epoch-13-avg-2-chunk-16-left-64.onnx', 'decoder-epoch-13-avg-2-chunk-16-left-64.onnx', 'joiner-epoch-13-avg-2-chunk-16-left-64.onnx', 'tokens.txt', 'keywords.txt', 'notes.txt',
        ]),
        throwsFormatException,
      );
    });

    test('rejects path-bearing, duplicate and role-ambiguous filenames before import', () {
      expect(
        () => KwsModelPack.validateSelectedFileNames([
          '../encoder-epoch-13-avg-2-chunk-16-left-64.onnx', 'decoder-epoch-13-avg-2-chunk-16-left-64.onnx', 'joiner-epoch-13-avg-2-chunk-16-left-64.onnx', 'tokens.txt', 'keywords.txt',
        ]),
        throwsFormatException,
      );
      expect(
        () => KwsModelPack.validateSelectedFileNames([
          'encoder-epoch-13-avg-2-chunk-16-left-64.onnx', 'decoder-epoch-13-avg-2-chunk-16-left-64.onnx', 'joiner-epoch-13-avg-2-chunk-16-left-64.onnx', 'tokens.txt', 'TOKENS.txt',
        ]),
        throwsFormatException,
      );
      expect(
        () => KwsModelPack.validateSelectedFileNames([
          'encoder-epoch-13-avg-2-chunk-16-left-64.onnx', 'encoder-epoch-12-avg-2-chunk-16-left-64.onnx', 'joiner-epoch-13-avg-2-chunk-16-left-64.onnx', 'tokens.txt', 'keywords.txt',
        ]),
        throwsFormatException,
      );
    });

    test('rejects a model role mismatch', () async {
      final manifest = File('${pack.path}/manifest.json');
      final json = jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
      json['role'] = 'asr';
      await manifest.writeAsString(jsonEncode(json));
      await expectLater(KwsModelPack.inspect(pack), throwsFormatException);
    });

    test('rejects a missing required file', () async {
      await File('${pack.path}/joiner-epoch-13-avg-2-chunk-16-left-64.onnx').delete();
      await expectLater(KwsModelPack.inspect(pack), throwsFormatException);
    });

    test('rejects a hash mismatch', () async {
      await File('${pack.path}/encoder-epoch-13-avg-2-chunk-16-left-64.onnx').writeAsBytes([9, 9, 9, 9]);
      await expectLater(KwsModelPack.inspect(pack), throwsFormatException);
    });

    test('rejects duplicate encoder candidates', () async {
      final extra = File('${pack.path}/encoder-other.onnx');
      await extra.writeAsBytes([1, 2, 3]);
      final manifest = File('${pack.path}/manifest.json');
      final json = jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
      final entries = json['files'] as List;
      entries.removeWhere((item) => item['name'] == 'decoder-epoch-13-avg-2-chunk-16-left-64.onnx');
      entries.add(_entry('encoder-other.onnx', [1, 2, 3]));
      await manifest.writeAsString(jsonEncode(json));
      await expectLater(KwsModelPack.inspect(pack), throwsFormatException);
    });

    test('rejects unsafe manifest filenames', () async {
      final manifest = File('${pack.path}/manifest.json');
      final json = jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
      final entries = json['files'] as List;
      entries.removeWhere((item) => item['name'] == 'tokens.txt');
      entries.add({'name': '../tokens.txt', 'sha256': List.filled(64, '0').join(), 'bytes': 1});
      await manifest.writeAsString(jsonEncode(json));
      await expectLater(KwsModelPack.inspect(pack), throwsFormatException);
    });


    test('rejects raw phrases that have not been tokenized for this model', () async {
      final manifest = File('${pack.path}/manifest.json');
      final json = jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
      await File('${pack.path}/keywords.txt').writeAsString('HEY NORYX\n');
      final entries = json['files'] as List;
      entries.removeWhere((item) => item['name'] == 'keywords.txt');
      entries.add(await _entryForFile(pack, 'keywords.txt'));
      await manifest.writeAsString(jsonEncode(json));
      await expectLater(KwsModelPack.inspect(pack), throwsFormatException);
    });

    test('rejects duplicate token IDs', () async {
      await File('${pack.path}/tokens.txt').writeAsString('N 0\nO 0\n');
      final manifest = File('${pack.path}/manifest.json');
      final json = jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
      final entries = json['files'] as List;
      entries.removeWhere((item) => item['name'] == 'tokens.txt');
      entries.add(await _entryForFile(pack, 'tokens.txt'));
      await manifest.writeAsString(jsonEncode(json));
      await expectLater(KwsModelPack.inspect(pack), throwsFormatException);
    });

    test('rejects out-of-range per-keyword threshold', () async {
      await File('${pack.path}/keywords.txt').writeAsString('N O R Y X #1.5\n');
      final manifest = File('${pack.path}/manifest.json');
      final json = jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
      final entries = json['files'] as List;
      entries.removeWhere((item) => item['name'] == 'keywords.txt');
      entries.add(await _entryForFile(pack, 'keywords.txt'));
      await manifest.writeAsString(jsonEncode(json));
      await expectLater(KwsModelPack.inspect(pack), throwsFormatException);
    });

    test('rejects a manifest with a non-five-file KWS payload', () async {
      final manifest = File('${pack.path}/manifest.json');
      final json = jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
      (json['files'] as List).add(_entry('extra.txt', [1]));
      await manifest.writeAsString(jsonEncode(json));
      await expectLater(KwsModelPack.inspect(pack), throwsFormatException);
    });

    test('accepts Unicode keyword labels generated by sherpa text2token', () async {
      await File('${pack.path}/keywords.txt').writeAsString('N O R Y X @NÓRYX\n');
      final manifest = File('${pack.path}/manifest.json');
      final json = jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
      final entries = json['files'] as List;
      entries.removeWhere((item) => item['name'] == 'keywords.txt');
      entries.add(await _entryForFile(pack, 'keywords.txt'));
      await manifest.writeAsString(jsonEncode(json));
      await expectLater(KwsModelPack.inspect(pack), completes);
    });

    test('rejects repeated keyword metadata fields and invalid metadata ordering', () async {
      for (final invalid in [
        'N O R Y X :1.0 :2.0\n',
        'N O R Y X #0.2 #0.3\n',
        'N O R Y X #0.2 :1.0\n',
      ]) {
        await File('${pack.path}/keywords.txt').writeAsString(invalid);
        final manifest = File('${pack.path}/manifest.json');
        final json = jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
        final entries = json['files'] as List;
        entries.removeWhere((item) => item['name'] == 'keywords.txt');
        entries.add(await _entryForFile(pack, 'keywords.txt'));
        await manifest.writeAsString(jsonEncode(json));
        await expectLater(KwsModelPack.inspect(pack), throwsFormatException);
      }
    });

    test('rejects empty keywords file', () async {
      await File('${pack.path}/keywords.txt').writeAsString('# comments only\n');
      final manifest = File('${pack.path}/manifest.json');
      final json = jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
      final entries = json['files'] as List;
      final updated = await _entryForFile(pack, 'keywords.txt');
      entries.removeWhere((item) => item['name'] == 'keywords.txt');
      entries.add(updated);
      await manifest.writeAsString(jsonEncode(json));
      await expectLater(KwsModelPack.inspect(pack), throwsFormatException);
    });
  });
}

Future<void> _writePack(
  Directory pack, {
  String encoderName = 'encoder-epoch-13-avg-2-chunk-16-left-64.onnx',
  String decoderName = 'decoder-epoch-13-avg-2-chunk-16-left-64.onnx',
  String joinerName = 'joiner-epoch-13-avg-2-chunk-16-left-64.onnx',
}) async {
  final files = <String, List<int>>{
    encoderName: [1, 2, 3],
    decoderName: [4, 5, 6],
    joinerName: [7, 8, 9],
    'tokens.txt': utf8.encode('N 0\nO 1\nR 2\nY 3\nX 4\n'),
    'keywords.txt': utf8.encode('N O R Y X :1.0 #0.25 @NORYX\n'),
  };
  for (final entry in files.entries) {
    await File('${pack.path}/${entry.key}').writeAsBytes(entry.value);
  }
  final manifest = {
    'role': 'kws',
    'status': 'imported_not_runtime_verified',
    'files': files.entries.map((e) => _entry(e.key, e.value)).toList(),
  };
  await File('${pack.path}/manifest.json').writeAsString(const JsonEncoder.withIndent('  ').convert(manifest));
}

Map<String, Object?> _entry(String name, List<int> bytes) => {
      'name': name,
      'bytes': bytes.length,
      'sha256': sha256.convert(bytes).toString(),
      'path': name,
    };

Future<Map<String, Object?>> _entryForFile(Directory directory, String name) async {
  final bytes = await File('${directory.path}/$name').readAsBytes();
  return _entry(name, bytes);
}
