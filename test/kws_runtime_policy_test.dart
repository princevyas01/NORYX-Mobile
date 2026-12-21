import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/models/kws_runtime_policy.dart';
import 'package:noryx_mobile/core/models/noryx_state.dart';

const _mib = 1024 * 1024;
const _gib = 1024 * _mib;

DeviceSnapshot _device({
  int totalRam = 8 * _gib,
  int availableRam = 4 * _gib,
  bool lowMemory = false,
  int memoryThreshold = 512 * _mib,
  String thermal = 'none',
  bool is64Bit = true,
  List<String> abis = const ['arm64-v8a'],
  int api = 35,
}) => DeviceSnapshot(
      model: 'Test handset',
      manufacturer: 'Test',
      androidVersion: '15',
      socModel: 'Test SoC',
      cpuCores: 8,
      apiLevel: api,
      supportedAbis: abis,
      totalRamBytes: totalRam,
      availableRamBytes: availableRam,
      freeStorageBytes: 20 * _gib,
      batteryPercent: 80,
      thermalStatus: thermal,
      lowMemory: lowMemory,
      memoryThresholdBytes: memoryThreshold,
      is64BitProcess: is64Bit,
    );

void main() {
  group('KWS resource admission', () {
    test('admits a cool ARM64 handset with healthy kernel RAM telemetry', () {
      final result = KwsRuntimePolicy.assess(device: _device(), modelBytes: 8 * _mib);
      expect(result.accepted, isTrue);
      expect(result.minimumAvailableBytes, greaterThanOrEqualTo(768 * _mib));
      expect(result.reason, contains('not a runtime or performance guarantee'));
    });

    test('rejects missing RAM telemetry, low-memory pressure and insufficient reserve', () {
      expect(KwsRuntimePolicy.assess(device: _device(memoryThreshold: 0), modelBytes: 8 * _mib).accepted, isFalse);
      expect(KwsRuntimePolicy.assess(device: _device(lowMemory: true), modelBytes: 8 * _mib).accepted, isFalse);
      expect(KwsRuntimePolicy.assess(device: _device(availableRam: 512 * _mib), modelBytes: 8 * _mib).accepted, isFalse);
      expect(KwsRuntimePolicy.assess(device: _device(availableRam: 9 * _gib), modelBytes: 8 * _mib).accepted, isFalse);
    });

    test('rejects unsupported ABI, 32-bit process and insufficient system RAM', () {
      expect(KwsRuntimePolicy.assess(device: _device(abis: ['armeabi-v7a'], is64Bit: false), modelBytes: 8 * _mib).accepted, isTrue);
      expect(KwsRuntimePolicy.assess(device: _device(is64Bit: false), modelBytes: 8 * _mib).accepted, isFalse);
      expect(KwsRuntimePolicy.assess(device: _device(totalRam: 1536 * _mib), modelBytes: 8 * _mib).accepted, isFalse);
    });

    test('rejects severe thermal states and invalid/oversized model packs', () {
      expect(KwsRuntimePolicy.assess(device: _device(thermal: 'severe'), modelBytes: 8 * _mib).accepted, isFalse);
      expect(KwsRuntimePolicy.assess(device: _device(thermal: 'critical'), modelBytes: 8 * _mib).accepted, isFalse);
      expect(KwsRuntimePolicy.assess(device: _device(), modelBytes: 0).accepted, isFalse);
      expect(KwsRuntimePolicy.assess(device: _device(), modelBytes: 193 * _mib).accepted, isFalse);
    });

    test('increases required headroom as KWS model pack grows', () {
      final small = KwsRuntimePolicy.assess(device: _device(), modelBytes: 4 * _mib);
      final large = KwsRuntimePolicy.assess(device: _device(), modelBytes: 150 * _mib);
      expect(large.minimumAvailableBytes, greaterThan(small.minimumAvailableBytes));
    });
  });
}
