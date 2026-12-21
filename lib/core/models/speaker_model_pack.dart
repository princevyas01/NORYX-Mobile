import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

/// A single, checksum-verified ONNX speaker-embedding model.
///
/// This verifies the locally imported file and its manifest only. It does not
/// prove that the ONNX graph is valid, suitable for the device, or calibrated.
class SpeakerModelPack {
  const SpeakerModelPack({
    required this.file,
    required this.name,
    required this.sha256,
    required this.bytes,
  });

  static const int maxModelBytes = 256 * 1024 * 1024;
  static const String manifestName = 'manifest.json';

  final File file;
  final String name;
  final String sha256;
  final int bytes;

  static Future<SpeakerModelPack> inspect(Directory directory) async {
    final dirType = await FileSystemEntity.type(directory.path, followLinks: false);
    if (dirType != FileSystemEntityType.directory) {
      throw const FormatException('Speaker model active directory is missing or is not a real directory.');
    }

    final manifestFile = File(p.join(directory.path, manifestName));
    if (await FileSystemEntity.type(manifestFile.path, followLinks: false) != FileSystemEntityType.file) {
      throw const FormatException('Speaker model manifest is missing or is not a regular file.');
    }

    final decoded = jsonDecode(await manifestFile.readAsString());
    if (decoded is! Map<String, dynamic> || decoded['role'] != 'speaker' ||
        decoded['status'] != 'imported_not_runtime_verified') {
      throw const FormatException('Speaker model manifest has an unsupported role or status.');
    }

    final entries = decoded['files'];
    if (entries is! List || entries.length != 1 || entries.single is! Map) {
      throw const FormatException('Exactly one speaker embedding ONNX model is required.');
    }
    final record = Map<String, dynamic>.from(entries.single as Map);
    final name = record['name'];
    final expectedHash = record['sha256'];
    final expectedBytes = record['bytes'];
    if (name is! String || name.isEmpty || p.basename(name) != name ||
        !name.toLowerCase().endsWith('.onnx')) {
      throw const FormatException('Speaker model manifest contains an unsafe ONNX filename.');
    }
    if (expectedHash is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(expectedHash) ||
        expectedBytes is! int || expectedBytes <= 0 || expectedBytes > maxModelBytes) {
      throw const FormatException('Speaker model manifest has an invalid size or SHA-256.');
    }

    final file = File(p.join(directory.path, name));
    if (await FileSystemEntity.type(file.path, followLinks: false) != FileSystemEntityType.file) {
      throw const FormatException('Speaker model must be a regular file, not a link or directory.');
    }
    final stat = await file.stat();
    if (stat.size != expectedBytes || stat.size <= 0 || stat.size > maxModelBytes) {
      throw const FormatException('Speaker model size does not match its manifest.');
    }
    final digest = await crypto.sha256.bind(file.openRead()).first;
    if (digest.toString() != expectedHash) {
      throw const FormatException('Speaker model SHA-256 verification failed.');
    }

    final visible = directory.listSync(followLinks: false)
        .where((entity) => entity is File && p.basename(entity.path) != manifestName)
        .toList(growable: false);
    if (visible.length != 1 || visible.single.path != file.path) {
      throw const FormatException('Unexpected files exist in the active speaker-model directory.');
    }

    return SpeakerModelPack(file: file, name: name, sha256: expectedHash, bytes: stat.size);
  }
}
