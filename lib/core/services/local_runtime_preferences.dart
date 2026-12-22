import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/local_runtime_policy.dart';
import '../models/noryx_state.dart';

class LocalRuntimeConfig {
  const LocalRuntimeConfig({
    this.contextSize = 2048,
    this.threadCount = 0,
    this.maxTokens = 384,
    this.gpuMode = GpuMode.cpuOnly,
  });

  final int contextSize;
  /// Zero means automatically choose a conservative number of CPU threads.
  final int threadCount;
  final int maxTokens;
  final GpuMode gpuMode;

  LocalRuntimeConfig copyWith({
    int? contextSize,
    int? threadCount,
    int? maxTokens,
    GpuMode? gpuMode,
  }) =>
      LocalRuntimeConfig(
        contextSize: contextSize ?? this.contextSize,
        threadCount: threadCount ?? this.threadCount,
        maxTokens: maxTokens ?? this.maxTokens,
        gpuMode: gpuMode ?? this.gpuMode,
      );

  LocalRuntimeConfig validated() {
    final safeContext = const [512, 1024, 2048, 4096].contains(contextSize) ? contextSize : 2048;
    final tokenOptions = const [128, 256, 384, 512];
    final safeTokens = tokenOptions.contains(maxTokens) && maxTokens <= safeContext ~/ 2
        ? maxTokens
        : (safeContext >= 1024 ? 384 : 128);
    return LocalRuntimeConfig(
      contextSize: safeContext,
      threadCount: const [0, 1, 2, 3, 4].contains(threadCount) ? threadCount : 0,
      maxTokens: safeTokens,
      // Vulkan offload is deliberately held disabled until the exact native
      // package artifact and the target handset backend have been verified.
      gpuMode: GpuMode.cpuOnly,
    );
  }
}

/// Stores local inference preferences on-device. No network access is involved.
class LocalRuntimePreferences {
  LocalRuntimePreferences._();
  static final instance = LocalRuntimePreferences._();

  static const _contextKey = 'local_runtime_context_size';
  static const _threadsKey = 'local_runtime_threads';
  static const _tokensKey = 'local_runtime_max_tokens';
  static const _gpuKey = 'local_runtime_gpu_mode';
  static const _selectedModelKey = 'local_runtime_selected_model_path';

  final FlutterSecureStorage _storage = FlutterSecureStorage();
  final ValueNotifier<String?> selectedModelPathListenable = ValueNotifier<String?>(null);

  Future<LocalRuntimeConfig> read() async {
    final context = int.tryParse((await _storage.read(key: _contextKey)) ?? '2048');
    final threads = int.tryParse((await _storage.read(key: _threadsKey)) ?? '0');
    final tokens = int.tryParse((await _storage.read(key: _tokensKey)) ?? '384');
    return LocalRuntimeConfig(
      contextSize: context ?? 2048,
      threadCount: threads ?? 0,
      maxTokens: tokens ?? 384,
      gpuMode: GpuMode.cpuOnly,
    ).validated();
  }

  Future<String?> readSelectedModelPath() async {
    final value = await _storage.read(key: _selectedModelKey);
    final path = value?.trim();
    final result = path == null || path.isEmpty ? null : path;
    selectedModelPathListenable.value = result;
    return result;
  }

  Future<void> selectModelPath(String path) async {
    final normalized = path.trim();
    if (normalized.isEmpty) throw ArgumentError('A model path cannot be empty.');
    await _storage.write(key: _selectedModelKey, value: normalized);
    selectedModelPathListenable.value = normalized;
  }

  Future<void> clearSelectedModelPath() async {
    await _storage.delete(key: _selectedModelKey);
    selectedModelPathListenable.value = null;
  }

  String _roleKey(ModelRole role) => 'local_runtime_selected_role_${role.name}';

  Future<String?> readSelectedRoleModel(ModelRole role) async {
    if (role == ModelRole.llm) return readSelectedModelPath();
    final value = (await _storage.read(key: _roleKey(role)))?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  Future<void> selectRoleModel(ModelRole role, String id) async {
    final normalized = id.trim();
    if (normalized.isEmpty) throw ArgumentError('A model identifier cannot be empty.');
    if (role == ModelRole.llm) {
      await selectModelPath(normalized);
      return;
    }
    await _storage.write(key: _roleKey(role), value: normalized);
  }

  Future<void> clearSelectedRoleModel(ModelRole role) {
    if (role == ModelRole.llm) return clearSelectedModelPath();
    return _storage.delete(key: _roleKey(role));
  }

  Future<void> save(LocalRuntimeConfig config) async {
    final value = config.validated();
    await _storage.write(key: _contextKey, value: '${value.contextSize}');
    await _storage.write(key: _threadsKey, value: '${value.threadCount}');
    await _storage.write(key: _tokensKey, value: '${value.maxTokens}');
    await _storage.write(
      key: _gpuKey,
      value: value.gpuMode == GpuMode.cpuOnly ? 'cpu' : 'auto',
    );
  }
}
