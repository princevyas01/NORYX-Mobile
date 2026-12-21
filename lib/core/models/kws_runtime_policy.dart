import 'noryx_state.dart';

class KwsRuntimeAssessment {
  const KwsRuntimeAssessment({
    required this.accepted,
    required this.reason,
    required this.minimumAvailableBytes,
  });

  final bool accepted;
  final String reason;
  final int minimumAvailableBytes;
}

/// Conservative gate for the diagnostic, CPU-only KWS stage.
/// This is a guardrail, not a prediction of exact native memory use.
class KwsRuntimePolicy {
  static const int _mib = 1024 * 1024;
  static const int _gib = 1024 * _mib;
  static const int _minimumTotalRam = 2 * _gib;
  static const int _minimumAvailable = 768 * _mib;
  static const int _fixedRuntimeReserve = 512 * _mib;

  static KwsRuntimeAssessment assess({
    required DeviceSnapshot device,
    required int modelBytes,
  }) {
    if (modelBytes <= 0 || modelBytes > 192 * _mib) {
      return _blocked('KWS model pack size is invalid or exceeds 192 MiB.', 0);
    }
    if (device.apiLevel < 26) {
      return _blocked('Android API 26 or newer is required.', 0);
    }
    final abiMatchesProcess = device.is64BitProcess
        ? device.supportedAbis.contains('arm64-v8a')
        : device.supportedAbis.contains('armeabi-v7a');
    if (!abiMatchesProcess) {
      return _blocked('The running Android process does not match a sherpa-supported ARM ABI.', 0);
    }
    if (device.totalRamBytes < _minimumTotalRam) {
      return _blocked('At least 2 GiB of kernel-accessible system RAM is required.', _minimumAvailable);
    }
    if (device.lowMemory) {
      return _blocked('Android currently reports low-memory pressure.', _minimumAvailable);
    }
    if (device.memoryThresholdBytes <= 0 || device.availableRamBytes <= 0 ||
        device.availableRamBytes > device.totalRamBytes ||
        device.memoryThresholdBytes > device.totalRamBytes) {
      return _blocked('Android RAM telemetry is missing or internally inconsistent.', _minimumAvailable);
    }

    final modelHeadroom = modelBytes * 2;
    final thresholdHeadroom = (device.memoryThresholdBytes * 1.25).ceil();
    final required = [
      _minimumAvailable,
      _fixedRuntimeReserve + modelHeadroom,
      thresholdHeadroom,
      (device.totalRamBytes * 0.08).ceil(),
    ].reduce((left, right) => left > right ? left : right);

    if (device.availableRamBytes < required) {
      return _blocked(
        'Available RAM is below the conservative KWS admission reserve '
        '(${_format(device.availableRamBytes)} available; ${_format(required)} required).',
        required,
      );
    }

    final thermal = (device.thermalStatus ?? 'unknown').toLowerCase();
    if (const {'severe', 'critical', 'emergency', 'shutdown'}.contains(thermal)) {
      return _blocked('Android thermal status is $thermal; KWS capture is blocked.', required);
    }

    return KwsRuntimeAssessment(
      accepted: true,
      reason: 'KWS CPU runtime admission passed with a conservative RAM reserve. This is not a runtime or performance guarantee.',
      minimumAvailableBytes: required,
    );
  }

  static KwsRuntimeAssessment _blocked(String reason, int required) => KwsRuntimeAssessment(
        accepted: false,
        reason: reason,
        minimumAvailableBytes: required,
      );

  static String _format(int bytes) => '${(bytes / _mib).toStringAsFixed(0)} MiB';
}
