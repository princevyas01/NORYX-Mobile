/// A bounded inspection of the GGUF header. Tensor payloads are never read.
/// The parser follows the little-endian GGUF v2/v3 layout published by ggml-org.
class GgufMetadata {
  const GgufMetadata({
    required this.version,
    required this.tensorCount,
    required this.metadataCount,
    required this.fileBytes,
    required this.architecture,
    required this.name,
    this.modelVersion,
    this.author,
    this.organization,
    this.declaredLicense,
    this.licenseName,
    this.licenseLink,
    this.repositoryUrl,
    this.homepageUrl,
    required this.fileType,
    required this.blockCount,
    required this.embeddingLength,
    required this.attentionHeadCount,
    required this.attentionHeadCountKv,
    required this.attentionKeyLength,
    required this.attentionValueLength,
    required this.contextLength,
  });

  final int version;
  final int tensorCount;
  final int metadataCount;
  final int fileBytes;
  final String? architecture;
  final String? name;
  final String? modelVersion;
  final String? author;
  final String? organization;
  /// Model-author-declared license metadata; it is not cryptographic proof of rights.
  final String? declaredLicense;
  final String? licenseName;
  final String? licenseLink;
  final String? repositoryUrl;
  final String? homepageUrl;
  /// `general.file_type` is the dominant tensor type, not a per-tensor audit.
  final int? fileType;

  String get quantizationLabel => switch (fileType) {
        0 => 'F32',
        1 => 'F16',
        2 => 'Q4_0',
        3 => 'Q4_1',
        4 => 'Q4_1_SOME_F16',
        5 => 'Q4_2 (legacy/unsupported)',
        6 => 'Q4_3 (legacy/unsupported)',
        7 => 'Q8_0',
        8 => 'Q5_0',
        9 => 'Q5_1',
        10 => 'Q2_K',
        11 => 'Q3_K_S',
        12 => 'Q3_K_M',
        13 => 'Q3_K_L',
        14 => 'Q4_K_S',
        15 => 'Q4_K_M',
        16 => 'Q5_K_S',
        17 => 'Q5_K_M',
        18 => 'Q6_K',
        null => 'Not declared',
        final value => 'GGUF file type $value',
      };
  final int? blockCount;
  final int? embeddingLength;
  final int? attentionHeadCount;
  final int? attentionHeadCountKv;
  final int? attentionKeyLength;
  final int? attentionValueLength;
  final int? contextLength;

  int? get headDimension {
    final embedding = embeddingLength;
    final heads = attentionHeadCount;
    if (embedding == null || heads == null || heads <= 0 || embedding % heads != 0) {
      return null;
    }
    return embedding ~/ heads;
  }

  /// Estimated F16 key/value cache bytes for a single sequence.
  /// Returns null when metadata is insufficient or internally inconsistent.
  int? estimateKvCacheBytes(int contextSize) {
    final layers = blockCount;
    final kvHeads = attentionHeadCountKv ?? attentionHeadCount;
    final fallbackHeadSize = headDimension;
    final keySize = attentionKeyLength ?? fallbackHeadSize;
    final valueSize = attentionValueLength ?? fallbackHeadSize;
    if (contextSize <= 0 || layers == null || kvHeads == null || keySize == null || valueSize == null) {
      return null;
    }
    if (layers <= 0 || kvHeads <= 0 || keySize <= 0 || valueSize <= 0) return null;
    // Reject impossible GQA metadata rather than calculating a deceptively
    // small cache. Some non-transformer architectures are not represented by
    // the conventional attention-key metadata and are blocked by admission.
    final queryHeads = attentionHeadCount;
    if (queryHeads != null && (queryHeads <= 0 || kvHeads > queryHeads || queryHeads % kvHeads != 0)) {
      return null;
    }
    if (keySize > 16 * 1024 * 1024 * 1024 - valueSize) return null;
    final dimensions = <int>[contextSize, layers, kvHeads, keySize + valueSize, 2];
    const maximumEstimate = 16 * 1024 * 1024 * 1024;
    var bytes = 1;
    for (final dimension in dimensions) {
      if (dimension <= 0 || bytes > maximumEstimate ~/ dimension) return null;
      bytes *= dimension;
    }
    // K and V, each 2 bytes per element (F16). Single active sequence.
    // Architectures with non-F16 cache types or sliding-window/hybrid layers
    // may use a different allocation; this remains an admission heuristic.
    return bytes;
  }

  Map<String, Object?> toJson() => {
        'version': version,
        'tensorCount': tensorCount,
        'metadataCount': metadataCount,
        'fileBytes': fileBytes,
        'architecture': architecture,
        'name': name,
        'modelVersion': modelVersion,
        'author': author,
        'organization': organization,
        'declaredLicense': declaredLicense,
        'licenseName': licenseName,
        'licenseLink': licenseLink,
        'repositoryUrl': repositoryUrl,
        'homepageUrl': homepageUrl,
        'fileType': fileType,
        'blockCount': blockCount,
        'embeddingLength': embeddingLength,
        'attentionHeadCount': attentionHeadCount,
        'attentionHeadCountKv': attentionHeadCountKv,
        'attentionKeyLength': attentionKeyLength,
        'attentionValueLength': attentionValueLength,
        'contextLength': contextLength,
      };
}
