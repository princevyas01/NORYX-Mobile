/// Verified direct-download GGUF catalog for explicit user-initiated downloads.
///
/// SECURITY BOUNDARY:
/// - Nothing in this catalog is ever downloaded automatically or in the background.
/// - Downloads require an explicit user tap over HTTPS only (redirects must stay HTTPS).
/// - Downloaded models generate text locally ONLY. They cannot place calls,
///   launch apps, send SMS/emails, read contacts, or bypass Android permissions
///   or BiometricPrompt confirmation gates.
class RecommendedGgufModel {
  const RecommendedGgufModel({
    required this.id,
    required this.name,
    required this.fileName,
    required this.downloadUrl,
    required this.approxSizeBytes,
    required this.estimatedPeakRamBytes,
    required this.license,
    required this.languages,
    required this.summary,
  });

  final String id;
  final String name;
  final String fileName;
  final String downloadUrl;
  final int approxSizeBytes;
  final int estimatedPeakRamBytes;
  final String license;
  final String languages;
  final String summary;

  /// Computes a transparent hardware-fit badge against the live Android RAM
  /// snapshot using the same conservative 20% (min 1.25 GiB) system reserve
  /// enforced by `LocalRuntimePolicy`.
  String fitLabel({required int totalRamBytes, required int availableRamBytes}) {
    if (totalRamBytes <= 0) return 'Check RAM';
    const minReserve = 1280 * 1024 * 1024;
    final twentyPct = (totalRamBytes * 0.20).ceil();
    final reserve = twentyPct > minReserve ? twentyPct : minReserve;
    final usable = availableRamBytes > 0 ? availableRamBytes - reserve : 0;
    final peakGiB = (estimatedPeakRamBytes / (1024 * 1024 * 1024)).toStringAsFixed(1);
    final totalGiB = totalRamBytes / (1024 * 1024 * 1024);

    if (availableRamBytes > 0 && estimatedPeakRamBytes > usable) {
      final needFreeGiB =
          ((estimatedPeakRamBytes + reserve) / (1024 * 1024 * 1024)).toStringAsFixed(1);
      return 'Needs ~$needFreeGiB GiB free RAM (close apps first)';
    }
    if (estimatedPeakRamBytes <= 1200 * 1024 * 1024 && totalGiB >= 4.0) {
      return 'Ultra-light · Ready now (~$peakGiB GiB peak)';
    }
    if (estimatedPeakRamBytes <= 2200 * 1024 * 1024 && totalGiB >= 6.0) {
      return 'Best quality fit (~$peakGiB GiB peak)';
    }
    if (estimatedPeakRamBytes <= 3400 * 1024 * 1024 && totalGiB >= 8.0) {
      return 'High quality (~$peakGiB GiB peak)';
    }
    return 'May exceed RAM reserve (~$peakGiB GiB peak)';
  }
}

const List<RecommendedGgufModel> kRecommendedGgufModels = [
  RecommendedGgufModel(
    id: 'qwen2.5-0.5b-q4km',
    name: 'Qwen2.5 0.5B Instruct (Q4_K_M)',
    fileName: 'qwen2.5-0.5b-instruct-q4_k_m.gguf',
    downloadUrl:
        'https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf',
    approxSizeBytes: 491400032,
    estimatedPeakRamBytes: 980 * 1024 * 1024,
    license: 'Apache-2.0',
    languages: 'English · Hindi · Multilingual',
    summary:
        'Smallest & fastest. Fits RMX3853 (~7.1 GiB RAM) even with background apps open; lowest heat.',
  ),
  RecommendedGgufModel(
    id: 'qwen2.5-1.5b-q4km',
    name: 'Qwen2.5 1.5B Instruct (Q4_K_M)',
    fileName: 'qwen2.5-1.5b-instruct-q4_k_m.gguf',
    downloadUrl:
        'https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf',
    approxSizeBytes: 1117320512,
    estimatedPeakRamBytes: 1750 * 1024 * 1024,
    license: 'Apache-2.0',
    languages: 'English · Hindi · Hinglish · Multilingual',
    summary:
        'Best balance of quality & speed on 7–8 GiB phones (close heavy apps if free RAM < 3.2 GiB).',
  ),
  RecommendedGgufModel(
    id: 'qwen2.5-3b-q4km',
    name: 'Qwen2.5 3B Instruct (Q4_K_M)',
    fileName: 'qwen2.5-3b-instruct-q4_k_m.gguf',
    downloadUrl:
        'https://huggingface.co/Qwen/Qwen2.5-3B-Instruct-GGUF/resolve/main/qwen2.5-3b-instruct-q4_k_m.gguf',
    approxSizeBytes: 2104932768,
    estimatedPeakRamBytes: 3000 * 1024 * 1024,
    license: 'Qwen Research (non-commercial — review license)',
    languages: 'English · Hindi · Hinglish · Multilingual',
    summary:
        'Stronger reasoning, higher RAM/thermal usage. Close background apps on 7 GiB RAM devices.',
  ),
];
