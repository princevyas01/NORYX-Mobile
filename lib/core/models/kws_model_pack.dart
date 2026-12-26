import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// A structurally complete sherpa-onnx streaming Zipformer2 transducer KWS pack.
/// This validates files and keyword tokenization, not ONNX graph semantics,
/// provenance, speaker identity, real-time performance, or detection accuracy.
class KwsModelPack {
  const KwsModelPack({
    required this.directory,
    required this.encoder,
    required this.decoder,
    required this.joiner,
    required this.tokens,
    required this.keywords,
    required this.fileHashes,
    required this.totalBytes,
  });

  final String directory;
  final String encoder;
  final String decoder;
  final String joiner;
  final String tokens;
  final String keywords;
  final Map<String, String> fileHashes;
  final int totalBytes;

  static const int maxManifestBytes = 64 * 1024;
  static const int maxOnnxBytes = 128 * 1024 * 1024;
  static const int maxTextBytes = 2 * 1024 * 1024;
  static const int maxTotalBytes = 192 * 1024 * 1024;
  static const int maxKeywordFileCharacters = 16 * 1024;
  static const int maxKeywordLines = 64;
  static const int maxTokenCount = 250_000;

  /// Known `-mobile` static-shape encoder that triggers an uncatchable C++
  /// Ort::Exception (`Input shape:{17,1,128}, requested shape:{8,2,1,128}`)
  /// inside sherpa-onnx 2.0.4 `/downsample/Reshape_1`.
  static const Set<String> incompatibleEncoderSha256 = {
    '7d5a25fbc14b423074fe0c58e1be388ccf3f1a815c649980232a0c47f81875e4',
  };

  static void validateSelectedFileNames(Iterable<String> input) {
    final names = input.toList(growable: false);
    if (names.length != 5) {
      throw const FormatException('Select exactly five KWS files: encoder, decoder, joiner, tokens.txt and keywords.txt.');
    }
    final lowerNames = <String>[];
    for (final raw in names) {
      final name = p.basename(raw.replaceAll('\\', '/'));
      if (name != raw || name.isEmpty || name == '.' || name == '..' ||
          name.contains('..') || name.contains('/') || name.contains('\\')) {
        throw const FormatException('KWS import contains an unsafe filename.');
      }
      lowerNames.add(name.toLowerCase());
    }
    if (lowerNames.toSet().length != 5) {
      throw const FormatException('KWS import contains duplicate filenames.');
    }
    bool hasOneRole(String role) => lowerNames.where((name) => _isOnnxRole(name, role)).length == 1;
    if (!hasOneRole('encoder') || !hasOneRole('decoder') || !hasOneRole('joiner') ||
        !lowerNames.contains('tokens.txt') || !lowerNames.contains('keywords.txt')) {
      throw const FormatException('KWS import must contain one encoder, one decoder, one joiner, tokens.txt and keywords.txt.');
    }
  }

  static Future<KwsModelPack> inspect(Directory directory) async {
    final canonicalDirectory = p.normalize(p.absolute(directory.path));
    if (await FileSystemEntity.type(canonicalDirectory, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FormatException('Wake-word model directory is missing or is not a real directory.');
    }

    final manifestFile = File(p.join(canonicalDirectory, 'manifest.json'));
    if (await FileSystemEntity.type(manifestFile.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const FormatException('Wake-word model manifest is missing or is invalid.');
    }
    final manifestStat = await manifestFile.stat();
    if (manifestStat.size <= 0 || manifestStat.size > maxManifestBytes) {
      throw const FormatException('Wake-word model manifest exceeds its size limit.');
    }

    final decoded = jsonDecode(await manifestFile.readAsString());
    if (decoded is! Map || decoded['role'] != 'kws' || decoded['files'] is! List) {
      throw const FormatException('Model manifest does not describe a KWS pack.');
    }
    final rawFiles = decoded['files'] as List;
    if (rawFiles.length != 5) {
      throw const FormatException('A Zipformer2 KWS pack must contain exactly five manifest entries.');
    }

    final manifestEntries = <String, Map<String, Object?>>{};
    for (final raw in rawFiles) {
      if (raw is! Map) {
        throw const FormatException('Model manifest contains a malformed file record.');
      }
      final name = raw['name'];
      if (name is! String || name.isEmpty || p.basename(name) != name ||
          name.contains('..') || name.contains('/') || name.contains('\\')) {
        throw const FormatException('Model manifest contains an unsafe filename.');
      }
      if (manifestEntries.containsKey(name)) {
        throw const FormatException('Model manifest contains duplicate filenames.');
      }
      manifestEntries[name] = Map<String, Object?>.from(raw);
    }

    final names = manifestEntries.keys.toList(growable: false);
    String select(String role, bool Function(String) accepts) {
      final matches = names.where(accepts).toList(growable: false);
      if (matches.length != 1) {
        throw FormatException('Expected exactly one $role file; found ${matches.length}.');
      }
      return matches.single;
    }

    final encoder = select('encoder', (n) => _isOnnxRole(n, 'encoder'));
    final decoder = select('decoder', (n) => _isOnnxRole(n, 'decoder'));
    final joiner = select('joiner', (n) => _isOnnxRole(n, 'joiner'));
    final tokens = select('tokens', (n) => n.toLowerCase() == 'tokens.txt');
    final keywords = select('keywords', (n) => n.toLowerCase() == 'keywords.txt');

    // A pack can contain individually valid ONNX files that belong to
    // different checkpoints or streaming chunk sizes. They are not a usable
    // transducer. Match the model variant suffix after removing each role and
    // an optional .int8 quantization suffix.
    final variants = [encoder, decoder, joiner]
        .map(_modelVariant)
        .toSet();
    if (variants.length != 1 ||
        !RegExp(r'^epoch-\d+-avg-\d+-chunk-(?:8|16)-left-\d+$').hasMatch(variants.single)) {
      throw const FormatException(
        'Encoder, decoder and joiner must use one supported Zipformer2 epoch, average and chunk-8/chunk-16 variant.',
      );
    }
    final selected = [encoder, decoder, joiner, tokens, keywords];
    final hashes = <String, String>{};
    var totalBytes = 0;

    for (final name in selected) {
      final file = File(p.join(canonicalDirectory, name));
      if (await FileSystemEntity.type(file.path, followLinks: false) != FileSystemEntityType.file) {
        throw FormatException('Required model file is missing or is not a regular file: $name');
      }
      final stat = await file.stat();
      final isOnnx = name.toLowerCase().endsWith('.onnx');
      final maxBytes = isOnnx ? maxOnnxBytes : maxTextBytes;
      if (stat.size <= 0 || stat.size > maxBytes) {
        throw FormatException('Model file size is outside the accepted bound: $name');
      }
      totalBytes += stat.size;
      if (totalBytes > maxTotalBytes) {
        throw const FormatException('KWS pack exceeds the total 192 MiB model-file limit.');
      }
      final entry = manifestEntries[name]!;
      if (entry['bytes'] != stat.size || entry['sha256'] is! String) {
        throw FormatException('Model manifest size/hash entry is invalid: $name');
      }
      final digest = await sha256.bind(file.openRead()).first;
      final expected = (entry['sha256'] as String).toLowerCase();
      if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(expected) || digest.toString() != expected) {
        throw FormatException('Model file integrity check failed: $name');
      }
      if (name == encoder && incompatibleEncoderSha256.contains(expected)) {
        throw const FormatException(
          'Legacy "-mobile" KWS encoder is incompatible with sherpa-onnx 2.0.4 (fixed reshape crash). '
          'Open Model Manager and download "Zipformer2 GigaSpeech 3.3M (EN)" to update.',
        );
      }
      hashes[name] = expected;
    }

    final tokenText = await File(p.join(canonicalDirectory, tokens)).readAsString();
    final vocabulary = _parseTokenVocabulary(tokenText);
    final keywordText = await File(p.join(canonicalDirectory, keywords)).readAsString();
    _validateKeywords(keywordText, vocabulary);

    return KwsModelPack(
      directory: canonicalDirectory,
      encoder: p.join(canonicalDirectory, encoder),
      decoder: p.join(canonicalDirectory, decoder),
      joiner: p.join(canonicalDirectory, joiner),
      tokens: p.join(canonicalDirectory, tokens),
      keywords: p.join(canonicalDirectory, keywords),
      fileHashes: Map.unmodifiable(hashes),
      totalBytes: totalBytes,
    );
  }

  static Set<String> _parseTokenVocabulary(String content) {
    final tokens = <String>{};
    final ids = <int>{};
    for (final raw in content.split(RegExp(r'\r?\n'))) {
      // A leading BOM is common in text exported by desktop tooling. Do not
      // interpret '#' as a comment marker: it can itself be a vocabulary token.
      final line = raw.replaceFirst('\uFEFF', '').trim();
      if (line.isEmpty) continue;
      final columns = line.split(RegExp(r'\s+'));
      if (columns.length < 2) {
        throw const FormatException('tokens.txt must contain token and integer ID columns.');
      }
      final id = int.tryParse(columns.last);
      final symbol = columns.sublist(0, columns.length - 1).join(' ');
      if (id == null || id < 0 || id > 5_000_000 || symbol.isEmpty || !tokens.add(symbol) || !ids.add(id)) {
        throw const FormatException('tokens.txt contains an invalid or duplicate token/ID.');
      }
      if (tokens.length > maxTokenCount) {
        throw const FormatException('tokens.txt exceeds the maximum vocabulary size.');
      }
    }
    if (tokens.isEmpty) throw const FormatException('tokens.txt has no usable vocabulary entries.');
    return tokens;
  }

  static void _validateKeywords(String content, Set<String> vocabulary) {
    if (content.isEmpty || content.length > maxKeywordFileCharacters) {
      throw const FormatException('keywords.txt is empty or exceeds its size limit.');
    }
    var validLines = 0;
    for (final raw in content.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      validLines++;
      if (validLines > maxKeywordLines) {
        throw const FormatException('keywords.txt contains too many keyword entries.');
      }
      final fields = line.split(RegExp(r'\s+'));
      final keywordTokens = <String>[];
      var metadataPhase = 0; // tokens -> score -> threshold -> label
      for (final field in fields) {
        if (field.startsWith(':')) {
          if (metadataPhase != 0 || !RegExp(r'^:(?:\d+(?:\.\d+)?|\.\d+)$').hasMatch(field)) {
            throw const FormatException('keywords.txt contains an invalid boosting score.');
          }
          metadataPhase = 1;
          final score = double.parse(field.substring(1));
          if (!score.isFinite || score <= 0 || score > 20) {
            throw const FormatException('Keyword boosting score must be between 0 and 20.');
          }
        } else if (field.startsWith('#')) {
          if (metadataPhase > 1 || !RegExp(r'^#(?:0(?:\.\d+)?|1(?:\.0+)?)$').hasMatch(field)) {
            throw const FormatException('keywords.txt contains an invalid trigger threshold.');
          }
          metadataPhase = 2;
        } else if (field.startsWith('@')) {
          if (metadataPhase > 2 || !RegExp(r'^@[^\s@]{1,64}$').hasMatch(field) ||
              field != fields.last) {
            throw const FormatException('keywords.txt contains an invalid keyword label.');
          }
          metadataPhase = 3;
        } else {
          if (metadataPhase != 0 || !vocabulary.contains(field)) {
            throw const FormatException('keywords.txt contains a token absent from tokens.txt or in the wrong position.');
          }
          keywordTokens.add(field);
        }
      }
      if (keywordTokens.isEmpty) {
        throw const FormatException('Each keyword entry must contain at least one vocabulary token.');
      }
    }
    if (validLines == 0) throw const FormatException('keywords.txt contains no usable keyword entries.');
  }

  static bool _isOnnxRole(String name, String role) {
    final lower = name.toLowerCase();
    return lower.endsWith('.onnx') &&
        (lower.startsWith('$role-') || lower.startsWith('${role}_'));
  }

  static String _modelVariant(String name) {
    return name
        .toLowerCase()
        .replaceFirst(RegExp(r'\.onnx$'), '')
        .replaceFirst(RegExp(r'^(encoder|decoder|joiner)[-_]'), '')
        .replaceFirst(RegExp(r'\.int8$'), '');
  }
}
