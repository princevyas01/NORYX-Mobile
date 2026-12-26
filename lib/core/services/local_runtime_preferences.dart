import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/local_runtime_policy.dart';
import '../models/noryx_state.dart';

/// Wake-word sensitivity presets for sherpa-onnx Zipformer2 KWS.
enum KwsSensitivity {
  strict(
    label: 'Strict',
    keywordsThreshold: 0.25,
    keywordsScore: 1.4,
    maxActivePaths: 6,
  ),
  balanced(
    label: 'Balanced',
    keywordsThreshold: 0.18,
    keywordsScore: 1.8,
    maxActivePaths: 6,
  ),
  sensitive(
    label: 'Sensitive',
    keywordsThreshold: 0.12,
    keywordsScore: 2.2,
    maxActivePaths: 6,
  );

  const KwsSensitivity({
    required this.label,
    required this.keywordsThreshold,
    required this.keywordsScore,
    required this.maxActivePaths,
  });

  final String label;
  final double keywordsThreshold;
  final double keywordsScore;
  final int maxActivePaths;

  static KwsSensitivity fromStorage(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    return KwsSensitivity.values
            .where((v) => v.name == normalized)
            .firstOrNull ??
        KwsSensitivity.balanced;
  }
}

/// Minimal key-value storage seam so preference recovery is unit-testable.
abstract interface class KeyValueStorage {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class _FlutterSecureKeyValueStorage implements KeyValueStorage {
  _FlutterSecureKeyValueStorage() : _storage = const FlutterSecureStorage();
  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class LocalRuntimeConfig {
  const LocalRuntimeConfig({
    this.contextSize = 2048,
    this.threadCount = 0,
    this.maxTokens = 128,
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
        : 128;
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
///
/// Recovers cleanly if Android Keystore / FlutterSecureStorage throws a corrupt
/// ciphertext error (e.g. `IllegalArgumentException: bad base-64`) by deleting
/// ONLY the unreadable non-secret preference key and falling back to safe defaults,
/// so Model Manager, ASR, TTS, and Assistant never hang or fail to load.
class LocalRuntimePreferences {
  LocalRuntimePreferences._(this._storage);

  /// Isolated constructor for unit tests verifying corrupt-storage recovery.
  LocalRuntimePreferences.forTesting(KeyValueStorage storage) : _storage = storage;

  static final instance = LocalRuntimePreferences._(_FlutterSecureKeyValueStorage());

  static const _contextKey = 'local_runtime_context_size';
  static const _threadsKey = 'local_runtime_threads';
  static const _tokensKey = 'local_runtime_max_tokens';
  static const _gpuKey = 'local_runtime_gpu_mode';
  static const _selectedModelKey = 'local_runtime_selected_model_path';
  static const _kokoroSpeakerIdKey = 'local_runtime_kokoro_speaker_id';
  static const _handsFreeQuickCallKey = 'local_runtime_hands_free_quick_call';
  static const _fastDeviceTtsKey = 'local_runtime_fast_device_tts_v2';
  static const _chimeOnlyRepliesKey = 'local_runtime_chime_only_replies_v1';
  static const _kwsSensitivityKey = 'local_runtime_kws_sensitivity';
  static const Set<int> validKokoroSpeakerIds = {2, 3, 9, 16, 26};
  static const int defaultKokoroSpeakerId = 3; // af_heart

  final KeyValueStorage _storage;
  final ValueNotifier<String?> selectedModelPathListenable = ValueNotifier<String?>(null);

  LocalRuntimeConfig? _cachedConfig;
  String? _cachedSelectedModelPath;
  bool _selectedModelLoaded = false;
  final Map<ModelRole, String?> _cachedRoleModels = {};
  int? _cachedKokoroSpeakerId;
  bool? _cachedHandsFreeQuickCall;
  bool? _cachedFastDeviceTts;
  bool? _cachedChimeOnlyReplies;
  KwsSensitivity? _cachedKwsSensitivity;

  /// Last non-fatal storage recovery warning (shown transparently in Model Manager).
  String? lastStorageWarning;

  void _invalidateMemoryCache() {
    _cachedConfig = null;
    _cachedSelectedModelPath = null;
    _selectedModelLoaded = false;
    _cachedRoleModels.clear();
    _cachedKokoroSpeakerId = null;
    _cachedHandsFreeQuickCall = null;
    _cachedFastDeviceTts = null;
    _cachedChimeOnlyReplies = null;
    _cachedKwsSensitivity = null;
  }

  Future<String?> _safeRead(String key) async {
    try {
      return await _storage.read(key);
    } on PlatformException catch (error) {
      final msg = '${error.code}: ${error.message ?? ''}';
      lastStorageWarning = 'Recovered unreadable local preference "$key" ($msg). Default restored.';
      try {
        await _storage.delete(key);
      } catch (_) {
        // Best-effort cleanup; never block UI or voice pipeline on a bad key.
      }
      return null;
    } on FormatException catch (error) {
      lastStorageWarning = 'Recovered malformed local preference "$key" (${error.message}). Default restored.';
      try {
        await _storage.delete(key);
      } catch (_) {}
      return null;
    }
  }

  Future<void> _safeWrite(String key, String value) async {
    try {
      await _storage.write(key, value);
    } on PlatformException {
      // One retry after deleting the potentially corrupted entry.
      try {
        await _storage.delete(key);
      } catch (_) {}
      await _storage.write(key, value);
    }
  }

  Future<void> _safeDelete(String key) async {
    try {
      await _storage.delete(key);
    } on PlatformException {
      // Key is already missing or unreadable.
    }
  }

  Future<LocalRuntimeConfig> read({bool forceRefresh = false}) async {
    if (!forceRefresh && _cachedConfig != null) return _cachedConfig!;
    final context = int.tryParse((await _safeRead(_contextKey)) ?? '2048');
    final threads = int.tryParse((await _safeRead(_threadsKey)) ?? '0');
    final tokens = int.tryParse((await _safeRead(_tokensKey)) ?? '128');
    final config = LocalRuntimeConfig(
      contextSize: context ?? 2048,
      threadCount: threads ?? 0,
      maxTokens: tokens ?? 128,
      gpuMode: GpuMode.cpuOnly,
    ).validated();
    _cachedConfig = config;
    return config;
  }

  Future<String?> readSelectedModelPath({bool forceRefresh = false}) async {
    if (!forceRefresh && _selectedModelLoaded) return _cachedSelectedModelPath;
    final value = await _safeRead(_selectedModelKey);
    final path = value?.trim();
    final result = path == null || path.isEmpty ? null : path;
    _cachedSelectedModelPath = result;
    _selectedModelLoaded = true;
    selectedModelPathListenable.value = result;
    return result;
  }

  Future<void> selectModelPath(String path) async {
    final normalized = path.trim();
    if (normalized.isEmpty) throw ArgumentError('A model path cannot be empty.');
    await _safeWrite(_selectedModelKey, normalized);
    _cachedSelectedModelPath = normalized;
    _selectedModelLoaded = true;
    selectedModelPathListenable.value = normalized;
  }

  Future<void> clearSelectedModelPath() async {
    await _safeDelete(_selectedModelKey);
    _cachedSelectedModelPath = null;
    _selectedModelLoaded = true;
    selectedModelPathListenable.value = null;
  }

  String _roleKey(ModelRole role) => 'local_runtime_selected_role_${role.name}';

  Future<String?> readSelectedRoleModel(ModelRole role, {bool forceRefresh = false}) async {
    if (role == ModelRole.llm) return readSelectedModelPath(forceRefresh: forceRefresh);
    if (!forceRefresh && _cachedRoleModels.containsKey(role)) {
      return _cachedRoleModels[role];
    }
    final value = (await _safeRead(_roleKey(role)))?.trim();
    final result = value == null || value.isEmpty ? null : value;
    _cachedRoleModels[role] = result;
    return result;
  }

  Future<void> selectRoleModel(ModelRole role, String id) async {
    final normalized = id.trim();
    if (normalized.isEmpty) throw ArgumentError('A model identifier cannot be empty.');
    if (role == ModelRole.llm) {
      await selectModelPath(normalized);
      return;
    }
    await _safeWrite(_roleKey(role), normalized);
    _cachedRoleModels[role] = normalized;
  }

  Future<void> clearSelectedRoleModel(ModelRole role) async {
    if (role == ModelRole.llm) {
      await clearSelectedModelPath();
      return;
    }
    await _safeDelete(_roleKey(role));
    _cachedRoleModels[role] = null;
  }

  Future<void> save(LocalRuntimeConfig config) async {
    final value = config.validated();
    await _safeWrite(_contextKey, '${value.contextSize}');
    await _safeWrite(_threadsKey, '${value.threadCount}');
    await _safeWrite(_tokensKey, '${value.maxTokens}');
    await _safeWrite(
      _gpuKey,
      value.gpuMode == GpuMode.cpuOnly ? 'cpu' : 'auto',
    );
    _cachedConfig = value;
  }

  Future<int> readKokoroSpeakerId({bool forceRefresh = false}) async {
    if (!forceRefresh && _cachedKokoroSpeakerId != null) {
      return _cachedKokoroSpeakerId!;
    }
    final raw = int.tryParse((await _safeRead(_kokoroSpeakerIdKey)) ?? '');
    final sid = (raw != null && validKokoroSpeakerIds.contains(raw))
        ? raw
        : defaultKokoroSpeakerId;
    _cachedKokoroSpeakerId = sid;
    return sid;
  }

  Future<void> saveKokoroSpeakerId(int sid) async {
    final safe = validKokoroSpeakerIds.contains(sid) ? sid : defaultKokoroSpeakerId;
    await _safeWrite(_kokoroSpeakerIdKey, '$safe');
    _cachedKokoroSpeakerId = safe;
  }

  /// Whether unique in-app Quick Contacts with direct calling allowed skip the
  /// OK / Yes confirmation prompt when invoked via the interactive UI/voice path.
  Future<bool> readHandsFreeQuickCall({bool forceRefresh = false}) async {
    if (!forceRefresh && _cachedHandsFreeQuickCall != null) {
      return _cachedHandsFreeQuickCall!;
    }
    final raw = (await _safeRead(_handsFreeQuickCallKey))?.trim().toLowerCase();
    final enabled = raw == null || raw.isEmpty ? true : raw == 'true';
    _cachedHandsFreeQuickCall = enabled;
    return enabled;
  }

  Future<void> saveHandsFreeQuickCall(bool enabled) async {
    await _safeWrite(_handsFreeQuickCallKey, enabled ? 'true' : 'false');
    _cachedHandsFreeQuickCall = enabled;
  }

  /// Whether NORYX prefers Android's strictly offline TextToSpeech (faster, less
  /// natural fallback) instead of bundled Kokoro v1.0 INT8 natural neural voice.
  /// Defaults to false so Kokoro v1.0 `af_heart` is the primary voice.
  Future<bool> readFastDeviceTts({bool forceRefresh = false}) async {
    if (!forceRefresh && _cachedFastDeviceTts != null) {
      return _cachedFastDeviceTts!;
    }
    final raw = (await _safeRead(_fastDeviceTtsKey))?.trim().toLowerCase();
    final enabled = raw == 'true';
    _cachedFastDeviceTts = enabled;
    return enabled;
  }

  Future<void> saveFastDeviceTts(bool enabled) async {
    await _safeWrite(_fastDeviceTtsKey, enabled ? 'true' : 'false');
    _cachedFastDeviceTts = enabled;
  }

  /// Whether NORYX replies with crisp instant chimes instead of spoken TTS.
  /// Defaults to true for fastest execution, lowest RAM, and lowest battery use.
  Future<bool> readChimeOnlyReplies({bool forceRefresh = false}) async {
    if (!forceRefresh && _cachedChimeOnlyReplies != null) {
      return _cachedChimeOnlyReplies!;
    }
    final raw = (await _safeRead(_chimeOnlyRepliesKey))?.trim().toLowerCase();
    final enabled = raw == null || raw.isEmpty ? true : raw == 'true';
    _cachedChimeOnlyReplies = enabled;
    return enabled;
  }

  Future<void> saveChimeOnlyReplies(bool enabled) async {
    await _safeWrite(_chimeOnlyRepliesKey, enabled ? 'true' : 'false');
    _cachedChimeOnlyReplies = enabled;
  }

  /// KWS wake-word sensitivity preset (`balanced` default).
  Future<KwsSensitivity> readKwsSensitivity({bool forceRefresh = false}) async {
    if (!forceRefresh && _cachedKwsSensitivity != null) {
      return _cachedKwsSensitivity!;
    }
    final raw = await _safeRead(_kwsSensitivityKey);
    final preset = KwsSensitivity.fromStorage(raw);
    _cachedKwsSensitivity = preset;
    return preset;
  }

  Future<void> saveKwsSensitivity(KwsSensitivity preset) async {
    await _safeWrite(_kwsSensitivityKey, preset.name);
    _cachedKwsSensitivity = preset;
  }

  /// Drops cached values so tests or manual refreshes re-read from storage.
  void clearMemoryCache() {
    _invalidateMemoryCache();
    lastStorageWarning = null;
  }
}
