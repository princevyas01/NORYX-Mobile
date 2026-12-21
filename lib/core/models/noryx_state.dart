enum AssistantMode { stopped, armed, processing, responding }

enum ModelRole { kws, vad, asr, tts, speaker, llm }

extension ModelRoleLabel on ModelRole {
  String get label => switch (this) {
        ModelRole.kws => 'Wake word',
        ModelRole.vad => 'Voice activity',
        ModelRole.asr => 'Speech recognition',
        ModelRole.tts => 'Neural voice',
        ModelRole.speaker => 'Owner verification',
        ModelRole.llm => 'Local language model',
      };
}

class DeviceSnapshot {
  const DeviceSnapshot({
    required this.model,
    required this.manufacturer,
    required this.androidVersion,
    required this.socModel,
    required this.cpuCores,
    required this.apiLevel,
    required this.supportedAbis,
    required this.totalRamBytes,
    required this.availableRamBytes,
    required this.freeStorageBytes,
    required this.batteryPercent,
    this.thermalStatus,
    this.lowMemory = false,
    this.memoryThresholdBytes = 0,
    this.is64BitProcess = false,
    this.glEsVersion,
    this.vulkanHardwareLevel,
    this.vulkanCompute = false,
  });

  final String model;
  final String manufacturer;
  final String androidVersion;
  final String socModel;
  final int cpuCores;
  final int apiLevel;
  final List<String> supportedAbis;
  /// Android ActivityManager.MemoryInfo.totalMem: system RAM accessible to the kernel.
  /// This is not an OEM virtual-RAM expansion or retail marketing figure.
  final int totalRamBytes;
  final int availableRamBytes;
  final int freeStorageBytes;
  final int batteryPercent;
  final String? thermalStatus;
  final bool lowMemory;
  final int memoryThresholdBytes;
  final bool is64BitProcess;
  final String? glEsVersion;
  final int? vulkanHardwareLevel;
  final bool vulkanCompute;

  factory DeviceSnapshot.fromMap(Map<dynamic, dynamic> map) => DeviceSnapshot(
        model: '${map['model'] ?? 'Unknown'}',
        manufacturer: '${map['manufacturer'] ?? 'Unknown'}',
        androidVersion: '${map['androidVersion'] ?? 'Unknown'}',
        socModel: '${map['socModel'] ?? 'Unknown'}',
        cpuCores: (map['cpuCores'] as num?)?.toInt() ?? 0,
        apiLevel: (map['apiLevel'] as num?)?.toInt() ?? 0,
        supportedAbis: (map['supportedAbis'] as List? ?? const []).map((e) => '$e').toList(),
        totalRamBytes: (map['totalRamBytes'] as num?)?.toInt() ?? 0,
        availableRamBytes: (map['availableRamBytes'] as num?)?.toInt() ?? 0,
        freeStorageBytes: (map['freeStorageBytes'] as num?)?.toInt() ?? 0,
        batteryPercent: _safeBatteryPercent(map['batteryPercent']),
        thermalStatus: map['thermalStatus']?.toString(),
        lowMemory: map['lowMemory'] == true,
        memoryThresholdBytes: (map['memoryThresholdBytes'] as num?)?.toInt() ?? 0,
        is64BitProcess: map['is64BitProcess'] == true,
        glEsVersion: map['glEsVersion']?.toString(),
        vulkanHardwareLevel: (map['vulkanHardwareLevel'] as num?)?.toInt(),
        vulkanCompute: map['vulkanCompute'] == true,
      );
}

class ContactMatch {
  const ContactMatch({required this.id, required this.name, required this.number});
  final String id;
  final String name;
  final String number;

  factory ContactMatch.fromMap(Map<dynamic, dynamic> map) => ContactMatch(
        id: '${map['id'] ?? ''}',
        name: '${map['name'] ?? ''}',
        number: '${map['number'] ?? ''}',
      );
}

int _safeBatteryPercent(Object? value) {
  final percent = (value as num?)?.toInt();
  return percent != null && percent >= 0 && percent <= 100 ? percent : -1;
}
