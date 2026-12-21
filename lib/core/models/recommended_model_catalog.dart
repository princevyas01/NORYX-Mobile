/// Verified direct-download GGUF catalog for explicit user-initiated downloads.
///
/// SECURITY BOUNDARY:
/// - Nothing in this catalog is ever downloaded automatically or in the background.
/// - Downloads require an explicit user tap over HTTPS only.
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

  /// Returns a hardware-fit badge based on the live device physical RAM.
  String fitLabel({required int totalRamBytes, required int availableRamBytes}) {
    if (totalRamBytes <= 0) return 'Check RAM';
    final totalGiB = totalRamBytes / (1024 * 1024 * 1024);
    final peakGiB = estimatedPeakRamBytes / (1024 * 1024 * 1024);
    if (availableRamBytes > 0 && estimatedPeakRamBytes > availableRamBytes) {
      return 'High RAM (close apps first)';
    }
    if (peakGiB <= 1.2 && totalGiB >= 4.0) return 'Ultra-light · Fastest';
    if (peakGiB <= 2.2 && totalGiB >= 6.0) return 'Best fit for this phone';
    if (peakGiB <= 3.4 && totalGiB >= 8.0) return 'High quality';
    return 'May exceed RAM reserve';
  }
}

const List<RecommendedGgufModel> kRecommendedGgufModels = [
  RecommendedGgufModel(
    id: 'qwen2.5-1.5b-q4km',
    name: 'Qwen2.5 1.5B Instruct (Q4_K_M)',
    fileName: 'qwen2.5-1.5b-instruct-q4_k_m.gguf',
    downloadUrl:
        'https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf',
    approxSizeBytes: 1117320512,
    estimatedPeakRamBytes: 1850 * 1024 * 1024,
    license: 'Apache-2.0',
    languages: 'English · Hindi · Hinglish · Multilingual',
    summary:
        'Best balance of speed, quality, and RAM headroom on 7–8 GiB phones (CPU-only on SM7675).',
  ),
  RecommendedGgufModel(
    id: 'qwen2.5-0.5b-q4km',
    name: 'Qwen2.5 0.5B Instruct (Q4_K_M)',
    fileName: 'qwen2.5-0.5b-instruct-q4_k_m.gguf',
    downloadUrl:
        'https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf',
    approxSizeBytes: 491400032,
    estimatedPeakRamBytes: 900 * 1024 * 1024,
    license: 'Apache-2.0',
    languages: 'English · Hindi · Multilingual',
    summary:
        'Smallest and fastest option. Leaves maximum free RAM while keeping low thermal load.',
  ),
  RecommendedGgufModel(
    id: 'qwen2.5-3b-q4km',
    name: 'Qwen2.5 3B Instruct (Q4_K_M)',
    fileName: 'qwen2.5-3b-instruct-q4_k_m.gguf',
    downloadUrl:
        'https://huggingface.co/Qwen/Qwen2.5-3B-Instruct-GGUF/resolve/main/qwen2.5-3b-instruct-q4_k_m.gguf',
    approxSizeBytes: 2104932768,
    estimatedPeakRamBytes: 3100 * 1024 * 1024,
    license: 'Qwen Research (non-commercial — review license)',
    languages: 'English · Hindi · Hinglish · Multilingual',
    summary:
        'Stronger reasoning, higher RAM/thermal usage. Close background apps on 7 GiB RAM devices.',
  ),
];
