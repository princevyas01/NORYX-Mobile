import 'gguf_metadata.dart';
import 'noryx_state.dart';

const int bytesPerMiB = 1024 * 1024;
const int bytesPerGiB = 1024 * bytesPerMiB;

enum GpuMode { automatic, cpuOnly }

class RuntimeBudgetAssessment {
  const RuntimeBudgetAssessment({
    required this.accepted,
    required this.reason,
    required this.modelBytes,
    required this.estimatedWeightsBytes,
    required this.estimatedKvCacheBytes,
    required this.estimatedRuntimeOverheadBytes,
    required this.requiredSystemReserveBytes,
    required this.availableSystemBytes,
    required this.availableAfterReserveBytes,
    required this.warnings,
  });

  final bool accepted;
  final String reason;
  final int modelBytes;
  final int estimatedWeightsBytes;
  final int estimatedKvCacheBytes;
  final int estimatedRuntimeOverheadBytes;
  final int requiredSystemReserveBytes;
  final int availableSystemBytes;
  final int availableAfterReserveBytes;
  final List<String> warnings;

  int get estimatedPeakBytes =>
      estimatedWeightsBytes + estimatedKvCacheBytes + estimatedRuntimeOverheadBytes;

  Map<String, Object?> toJson() => {
        'accepted': accepted,
        'reason': reason,
        'modelBytes': modelBytes,
        'estimatedWeightsBytes': estimatedWeightsBytes,
        'estimatedKvCacheBytes': estimatedKvCacheBytes,
        'estimatedRuntimeOverheadBytes': estimatedRuntimeOverheadBytes,
        'requiredSystemReserveBytes': requiredSystemReserveBytes,
        'availableSystemBytes': availableSystemBytes,
        'availableAfterReserveBytes': availableAfterReserveBytes,
        'estimatedPeakBytes': estimatedPeakBytes,
        'warnings': warnings,
      };
}

/// Conservative admission policy for mobile LLM loading.
/// This is a refusal heuristic, not a promise that native allocations will fit.
class LocalRuntimePolicy {
  static const int _minimumReserveBytes = 1280 * bytesPerMiB;
  static const int _runtimeOverheadBytes = 384 * bytesPerMiB;

  static RuntimeBudgetAssessment assess({
    required DeviceSnapshot device,
    required GgufMetadata metadata,
    required int contextSize,
  }) {
    final warnings = <String>[];
    final modelBytes = metadata.fileBytes;
    final kvEstimate = metadata.estimateKvCacheBytes(contextSize);
    final kvBytes = kvEstimate ?? 0;
    final weightsBytes = (modelBytes * 1.20).ceil();
    final reserve = [
      _minimumReserveBytes,
      (device.totalRamBytes * 0.20).ceil(),
      device.memoryThresholdBytes,
    ].reduce((a, b) => a > b ? a : b);
    final available = device.availableRamBytes;
    final availableAfterReserve = available - reserve;
    final peak = weightsBytes + kvBytes + _runtimeOverheadBytes;

    String? refusal;
    if (metadata.tensorCount <= 0) {
      refusal = 'The GGUF contains no tensors. Vocabulary-only or metadata-only GGUF files cannot be loaded as a language model.';
    } else if (device.memoryThresholdBytes <= 0 || device.totalRamBytes <= 0 || available <= 0) {
      refusal = 'Android did not provide trustworthy kernel-accessible/available system memory and memory-threshold readings. Model loading is blocked.';
    } else if (available > device.totalRamBytes || device.memoryThresholdBytes > device.totalRamBytes) {
      refusal = 'Android returned an available-memory or low-memory-threshold reading greater than Android-reported kernel-accessible system RAM. Model loading is blocked until memory readings are trustworthy.';
    } else if (metadata.contextLength == null || metadata.contextLength! <= 0) {
      refusal = 'The GGUF header does not declare a supported context length. Model loading is blocked rather than assuming one.';
    } else if (kvEstimate == null) {
      refusal = 'The GGUF header does not provide enough recognized attention metadata to estimate its KV cache safely. Model loading is blocked.';
    } else if (!device.supportedAbis.contains('arm64-v8a') || !device.is64BitProcess) {
      refusal = 'The current local GGUF runtime requires an actual 64-bit Android app process on an arm64-v8a device. Device-supported ABIs alone are not sufficient.';
    } else if (device.lowMemory) {
      refusal = 'Android reports a low-memory condition. Close or wait for other workload to finish before loading a model.';
    } else if (_isSevereThermal(device.thermalStatus)) {
      refusal = 'The device is thermally constrained (${device.thermalStatus}). Let it cool before loading an LLM.';
    } else if (modelBytes <= 0 || modelBytes > device.totalRamBytes) {
      refusal = 'The selected file size is invalid or exceeds Android-reported kernel-accessible system RAM.';
    } else if (metadata.contextLength != null && contextSize > metadata.contextLength!) {
      refusal = 'The selected context ($contextSize) exceeds the model metadata context limit (${metadata.contextLength}).';
    } else if (availableAfterReserve < peak) {
      refusal = 'Insufficient available RAM after preserving the NORYX safety reserve. Estimated peak: ${_format(peak)}; available after reserve: ${_format(availableAfterReserve < 0 ? 0 : availableAfterReserve)}.';
    }

    if (kvEstimate != null) {
      warnings.add('KV-cache size is an F16 planning estimate. Architecture-specific cache layouts, quantized caches and sliding-window attention may change actual memory use.');
    }
    if (metadata.architecture != null) {
      warnings.add('GGUF architecture metadata was read, but support by this exact native llama.cpp binary has not been confirmed. A successful memory admission is not a compatibility guarantee.');
    }
    if (metadata.fileType == null) {
      warnings.add('The GGUF does not declare general.file_type. Per-tensor quantization was not inspected.');
    }
    if (device.thermalStatus == null || device.thermalStatus == 'unknown') {
      warnings.add('Android thermal status is unavailable. Runtime admission cannot guarantee sustained thermal headroom.');
    }
    if (device.thermalStatus == 'moderate') {
      warnings.add('Moderate thermal state detected. CPU threads will be capped to reduce sustained heat.');
    }
    if (device.batteryPercent >= 0 && device.batteryPercent <= 10) {
      warnings.add('Battery is at or below 10%. Keep the device connected to power during inference.');
    }

    return RuntimeBudgetAssessment(
      accepted: refusal == null,
      reason: refusal ?? 'Memory admission passed. Native allocation may still fail; model load is monitored and remains recoverable.',
      modelBytes: modelBytes,
      estimatedWeightsBytes: weightsBytes,
      estimatedKvCacheBytes: kvBytes,
      estimatedRuntimeOverheadBytes: _runtimeOverheadBytes,
      requiredSystemReserveBytes: reserve,
      availableSystemBytes: available,
      availableAfterReserveBytes: availableAfterReserve,
      warnings: List.unmodifiable(warnings),
    );
  }

  static bool _isSevereThermal(String? status) => const {
        'severe',
        'critical',
        'emergency',
        'shutdown',
      }.contains(status?.toLowerCase());

  /// Emergency guard used while inference is active. It intentionally stops
  /// generation before Android's system low-memory killer is likely to act.
  static String? liveInterruptionReason(DeviceSnapshot device) {
    if (device.totalRamBytes <= 0 || device.availableRamBytes <= 0 || device.memoryThresholdBytes <= 0) {
      return 'Live Android memory or low-memory-threshold readings became unavailable or invalid.';
    }
    if (device.availableRamBytes > device.totalRamBytes || device.memoryThresholdBytes > device.totalRamBytes) {
      return 'Live Android memory readings became inconsistent.';
    }
    if (device.lowMemory) return 'Android entered a low-memory state.';
    if (_isSevereThermal(device.thermalStatus)) {
      return 'Device thermal state reached ${device.thermalStatus}.';
    }
    final requiredReserve = [
      _minimumReserveBytes,
      (device.totalRamBytes * 0.20).ceil(),
      device.memoryThresholdBytes,
    ].reduce((left, right) => left > right ? left : right);
    if (device.availableRamBytes < requiredReserve) {
      return 'Available system RAM fell below NORYX\'s required system reserve during inference.';
    }
    return null;
  }

  static int recommendedThreads(DeviceSnapshot device, {int configured = 0}) {
    final physical = device.cpuCores <= 0 ? 2 : device.cpuCores;
    final safeMaximum = (physical - 1).clamp(1, 4).toInt();
    if (configured > 0) return configured.clamp(1, safeMaximum).toInt();
    if (device.thermalStatus == 'moderate') return safeMaximum.clamp(1, 2).toInt();
    return safeMaximum;
  }

  static String formatBytes(int bytes) => _format(bytes);

  static String _format(int bytes) {
    if (bytes <= 0) return '0 MiB';
    if (bytes >= bytesPerGiB) return '${(bytes / bytesPerGiB).toStringAsFixed(2)} GiB';
    return '${(bytes / bytesPerMiB).toStringAsFixed(0)} MiB';
  }
}
