import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/gguf_metadata.dart';

/// Reads only the bounded GGUF metadata header. It does not load tensor
/// weights or validate the complete tensor descriptor/data section; the native
/// inference loader remains responsible for full model-format validation.
class GgufInspector {
  static const int _maxMetadataEntries = 100000;
  static const int _maxStringBytes = 1024 * 1024;
  static const int _maxKeyBytes = 1024;
  static const int _maxCapturedStringBytes = 4096;
  static const int _maxArrayElements = 500000;
  static const int _maxHeaderBytes = 64 * 1024 * 1024;

  static const Map<int, int> _scalarWidths = {
    0: 1, // UINT8
    1: 1, // INT8
    2: 2, // UINT16
    3: 2, // INT16
    4: 4, // UINT32
    5: 4, // INT32
    6: 4, // FLOAT32
    7: 1, // BOOL
    10: 8, // UINT64
    11: 8, // INT64
    12: 8, // FLOAT64
  };

  static const Set<String> _wanted = {
    'general.architecture',
    'general.name',
    'general.version',
    'general.author',
    'general.organization',
    'general.license',
    'general.license.name',
    'general.license.link',
    'general.repo_url',
    'general.url',
    'general.file_type',
  };

  static const Set<String> _architectureSuffixes = {
    '.block_count',
    '.embedding_length',
    '.attention.head_count',
    '.attention.head_count_kv',
    '.attention.key_length',
    '.attention.value_length',
    '.context_length',
  };

  static Future<GgufMetadata> inspect(File file) async {
    if (!await file.exists()) throw const FormatException('GGUF file does not exist.');
    final length = await file.length();
    if (length < 24) throw const FormatException('File is too small to contain a GGUF header.');

    final input = await file.open(mode: FileMode.read);
    try {
      final magic = utf8.decode(await _readExact(input, 4, fileLength: length));
      if (magic != 'GGUF') throw const FormatException('Invalid GGUF magic. The file may not be a GGUF model.');
      final version = await _readU32(input, length);
      if (version < 2 || version > 3) {
        throw FormatException('Unsupported GGUF version $version. This inspector accepts versions 2 and 3.');
      }
      final tensorCount = await _readU64(input, length);
      final metadataCount = await _readU64(input, length);
      if (tensorCount > 10000000) {
        throw const FormatException('GGUF tensor count exceeds the safety limit.');
      }
      if (metadataCount > _maxMetadataEntries) {
        throw const FormatException('GGUF metadata count exceeds the safety limit.');
      }

      final values = <String, Object?>{};
      final seenKeys = <String>{};
      for (var index = 0; index < metadataCount; index++) {
        final key = await _readString(input, length, isKey: true);
        if (key.isEmpty) throw const FormatException('GGUF metadata keys cannot be empty.');
        if (!seenKeys.add(key)) {
          throw FormatException('GGUF metadata contains a duplicate key: $key');
        }
        final type = await _readU32(input, length);
        final capture = _wanted.contains(key) || _isArchitectureParameter(key);
        _validateCapturedType(key, type);
        final value = await _readValue(input, type, length, capture: capture);
        if (capture) values[key] = value;
        if (await input.position() > _maxHeaderBytes) {
          throw const FormatException('GGUF metadata header exceeds the 64 MiB inspection limit.');
        }
      }

      final architecture = values['general.architecture'] as String?;
      if (architecture != null && !RegExp(r'^[a-z0-9]+$').hasMatch(architecture)) {
        throw const FormatException('GGUF architecture must use only lowercase ASCII letters and digits.');
      }
      int? numeric(String suffix) {
        if (architecture == null || architecture.isEmpty) return null;
        final value = values['$architecture.$suffix'];
        return value as int?;
      }

      final metadata = GgufMetadata(
        version: version,
        tensorCount: tensorCount,
        metadataCount: metadataCount,
        fileBytes: length,
        architecture: architecture,
        name: values['general.name'] as String?,
        modelVersion: values['general.version'] as String?,
        author: values['general.author'] as String?,
        organization: values['general.organization'] as String?,
        declaredLicense: values['general.license'] as String?,
        licenseName: values['general.license.name'] as String?,
        licenseLink: values['general.license.link'] as String?,
        repositoryUrl: values['general.repo_url'] as String?,
        homepageUrl: values['general.url'] as String?,
        fileType: values['general.file_type'] is int ? values['general.file_type'] as int : null,
        blockCount: numeric('block_count'),
        embeddingLength: numeric('embedding_length'),
        attentionHeadCount: numeric('attention.head_count'),
        attentionHeadCountKv: numeric('attention.head_count_kv'),
        attentionKeyLength: numeric('attention.key_length'),
        attentionValueLength: numeric('attention.value_length'),
        contextLength: numeric('context_length'),
      );
      return metadata;
    } on RangeError catch (_) {
      throw const FormatException('GGUF header is truncated or contains an invalid length.');
    } finally {
      await input.close();
    }
  }

  static void _validateCapturedType(String key, int type) {
    if (_wanted.contains(key) && key != 'general.file_type' && type != 8) {
      throw FormatException('GGUF metadata "$key" must contain a string.');
    }
    if (key == 'general.file_type' && type != 4) {
      throw const FormatException('GGUF general.file_type metadata must contain a UINT32 value.');
    }
    if (_isArchitectureParameter(key) &&
        !const {0, 1, 2, 3, 4, 5, 10, 11}.contains(type)) {
      throw FormatException('GGUF architecture metadata "$key" must contain an integer scalar.');
    }
  }

  static bool _readBoolean(int value) {
    if (value != 0 && value != 1) {
      throw const FormatException('GGUF boolean metadata must be encoded as 0 or 1.');
    }
    return value == 1;
  }

  static bool _isArchitectureParameter(String key) {
    return _architectureSuffixes.any(key.endsWith);
  }

  static Future<Object?> _readValue(
    RandomAccessFile input,
    int type,
    int fileLength, {
    required bool capture,
  }) async {
    if (type == 8) return _readString(input, fileLength, capture: capture);
    if (type == 9) {
      final elementType = await _readU32(input, fileLength);
      final count = await _readU64(input, fileLength);
      if (count > _maxArrayElements) throw const FormatException('GGUF metadata array exceeds the safety limit.');
      if (elementType == 8) {
        for (var i = 0; i < count; i++) {
          await _readString(input, fileLength, capture: false);
        }
      } else if (elementType == 7) {
        // BOOL arrays are byte encoded. Validate even uncaptured arrays rather
        // than silently accepting malformed metadata.
        final bytes = await _readExact(input, count, fileLength: fileLength);
        if (bytes.any((value) => value != 0 && value != 1)) {
          throw const FormatException('GGUF boolean array elements must be encoded as 0 or 1.');
        }
      } else {
        final width = _scalarWidths[elementType];
        if (width == null) throw FormatException('Unsupported GGUF metadata array element type $elementType.');
        await _skip(input, count * width, fileLength);
      }
      return null;
    }

    final width = _scalarWidths[type];
    if (width == null) throw FormatException('Unsupported GGUF metadata value type $type.');
    final bytes = await _readExact(input, width, fileLength: fileLength);
    final data = ByteData.sublistView(bytes);
    return switch (type) {
      0 => data.getUint8(0),
      1 => data.getInt8(0),
      2 => data.getUint16(0, Endian.little),
      3 => data.getInt16(0, Endian.little),
      4 => data.getUint32(0, Endian.little),
      5 => data.getInt32(0, Endian.little),
      6 => data.getFloat32(0, Endian.little),
      7 => _readBoolean(data.getUint8(0)),
      10 => _checkedUint64(data.getUint64(0, Endian.little)),
      11 => data.getInt64(0, Endian.little),
      12 => data.getFloat64(0, Endian.little),
      _ => null,
    };
  }

  static Future<String> _readString(
    RandomAccessFile input,
    int fileLength, {
    bool capture = true,
    bool isKey = false,
  }) async {
    final stringLength = await _readU64(input, fileLength);
    if (stringLength > _maxStringBytes) {
      throw const FormatException('GGUF metadata string exceeds the 1 MiB safety limit.');
    }
    if (isKey && stringLength > _maxKeyBytes) {
      throw const FormatException('GGUF metadata key exceeds the 1 KiB safety limit.');
    }
    if (capture && stringLength > _maxCapturedStringBytes) {
      throw const FormatException('Captured GGUF model identity metadata exceeds the 4 KiB display safety limit.');
    }
    if (capture || isKey) {
      final bytes = await _readExact(input, stringLength, fileLength: fileLength);
      final value = utf8.decode(bytes);
      if (isKey && value.contains('\u0000')) {
        throw const FormatException('GGUF metadata keys cannot contain null bytes.');
      }
      return value;
    }
    await _skip(input, stringLength, fileLength);
    return '';
  }

  static Future<Uint8List> _readExact(
    RandomAccessFile input,
    int length, {
    required int fileLength,
  }) async {
    if (length < 0 || length > _maxHeaderBytes) throw const FormatException('Invalid GGUF header field length.');
    final pos = await input.position();
    if (pos + length > _maxHeaderBytes) {
      throw const FormatException('GGUF metadata header exceeds the 64 MiB inspection limit.');
    }
    if (pos + length > fileLength) throw const FormatException('Unexpected end of GGUF file.');
    final bytes = await input.read(length);
    if (bytes.length != length) throw const FormatException('Unexpected end of GGUF file.');
    return bytes;
  }

  static Future<void> _skip(RandomAccessFile input, int bytes, int fileLength) async {
    final pos = await input.position();
    if (bytes < 0 || pos + bytes > fileLength) {
      throw const FormatException('GGUF metadata points beyond the end of the file.');
    }
    if (pos + bytes > _maxHeaderBytes) {
      throw const FormatException('GGUF metadata header exceeds the 64 MiB inspection limit.');
    }
    await input.setPosition(pos + bytes);
  }

  static Future<int> _readU32(RandomAccessFile input, int fileLength) async {
    final data = ByteData.sublistView(await _readExact(input, 4, fileLength: fileLength));
    return data.getUint32(0, Endian.little);
  }

  static Future<int> _readU64(RandomAccessFile input, int fileLength) async {
    final data = ByteData.sublistView(await _readExact(input, 8, fileLength: fileLength));
    final value = data.getUint64(0, Endian.little);
    return _checkedUint64(value);
  }

  static int _checkedUint64(int value) {
    // Dart VM integers are signed; a uint64 with its high bit set can appear
    // negative. Reject it in header counts/lengths and scalar metadata alike.
    if (value < 0 || value > 0x7fffffffffffffff) {
      throw const FormatException('GGUF integer exceeds the supported signed range.');
    }
    return value;
  }
}
