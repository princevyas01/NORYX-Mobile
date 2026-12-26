import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/models/gguf_metadata.dart';
import '../../core/models/local_runtime_policy.dart';
import '../../core/models/noryx_state.dart';
import '../../core/models/recommended_model_catalog.dart';
import '../../core/services/android_bridge.dart';
import '../../core/services/gguf_inspector.dart';
import '../../core/services/local_llm_service.dart';
import '../../core/services/local_runtime_preferences.dart';
import '../../core/services/model_store.dart';
import '../../core/services/noryx_tts_service.dart';
import '../../core/theme/noryx_theme.dart';

class ModelsScreen extends StatefulWidget {
  const ModelsScreen({super.key});

  @override
  State<ModelsScreen> createState() => _ModelsScreenState();
}

class _ModelsScreenState extends State<ModelsScreen> {
  final _store = ModelStore();
  final _llm = LocalLlmService.instance;
  final _prefs = LocalRuntimePreferences.instance;

  Map<ModelRole, List<FileSystemEntity>> _files = const {};
  Set<String> _installedIds = const {};
  final Map<ModelRole, String?> _selectedRoleIds = {};
  LocalRuntimeConfig _config = const LocalRuntimeConfig();
  DeviceSnapshot? _device;
  final Map<String, GgufMetadata> _metadata = {};
  final Map<String, RuntimeBudgetAssessment> _assessments = {};
  final Map<String, Future<int>> _fileSizeFutures = {};

  bool _loadingInventory = true;
  bool _loadingDevice = true;
  bool _savingConfig = false;
  bool _importingLocal = false;
  String? _workingPath;
  String? _selectedModelPath;
  String? _status;
  bool _statusIsError = false;
  VoidCallback? _setupListener;
  bool _lastSetupInstalled = false;

  @override
  void initState() {
    super.initState();
    _lastSetupInstalled = BundledModelBootstrapper.state.value.installed;
    _setupListener = () {
      final nowInstalled = BundledModelBootstrapper.state.value.installed;
      if (nowInstalled && !_lastSetupInstalled) {
        _lastSetupInstalled = true;
        unawaited(_loadAll());
      } else {
        _lastSetupInstalled = nowInstalled;
      }
    };
    BundledModelBootstrapper.state.addListener(_setupListener!);
    _loadAll();
    unawaited(NoryxTtsService.instance.loadVoicePreferences());
    unawaited(BundledModelBootstrapper.ensureInstalledInBackground());
  }

  @override
  void dispose() {
    final listener = _setupListener;
    if (listener != null) {
      BundledModelBootstrapper.state.removeListener(listener);
    }
    super.dispose();
  }

  void _setStatus(String message, {bool isError = false}) {
    if (!mounted) return;
    setState(() {
      _status = message;
      _statusIsError = isError;
    });
  }

  Future<void> _loadAll({bool forcePrefsRefresh = false}) async {
    await Future.wait([
      _refreshInventory(),
      _loadConfiguration(forceRefresh: forcePrefsRefresh),
      _loadDeviceSnapshot(),
      _loadSelectedModels(forceRefresh: forcePrefsRefresh),
    ]);
    await _autoReconnectInstalledRolesIfUnset();
  }

  /// Automatically connects installed bundled/local roles when nothing is
  /// selected yet. Only auto-reconnects LLM when secure storage recovered a
  /// corrupt key so an explicit user "Disconnect" is always respected.
  Future<void> _autoReconnectInstalledRolesIfUnset() async {
    var changed = false;
    for (final role in ModelRole.values) {
      if (role == ModelRole.llm) continue;
      final existingId = _selectedRoleIds[role];
      if (existingId != null && !kRetiredBundledModelIds.contains(existingId)) continue;
      final preferred = _bundledDefaultForRole(role);
      if (preferred != null && _installedIds.contains(preferred)) {
        _selectedRoleIds[role] = preferred;
        await _prefs.selectRoleModel(role, preferred);
        changed = true;
        continue;
      }
      final localMatch = localBundledVoiceEntriesForRole(role)
          .where((e) => _installedIds.contains(e.id))
          .firstOrNull;
      if (localMatch != null) {
        _selectedRoleIds[role] = localMatch.id;
        await _prefs.selectRoleModel(role, localMatch.id);
        changed = true;
        continue;
      }
      final match = catalogEntriesForRole(role)
          .where((e) => _installedIds.contains(e.id))
          .firstOrNull;
      if (match != null) {
        _selectedRoleIds[role] = match.id;
        await _prefs.selectRoleModel(role, match.id);
        changed = true;
      }
    }
    if (_selectedModelPath == null && _prefs.lastStorageWarning != null) {
      final finetuned = _findLlmFileByName(kFinetunedLocalModelFileName);
      if (finetuned != null) {
        _selectedModelPath = finetuned.path;
        await _prefs.selectModelPath(finetuned.path);
        changed = true;
      }
    }
    if (changed && mounted) setState(() {});
  }

  static String? _bundledDefaultForRole(ModelRole role) => switch (role) {
        ModelRole.kws => 'kws-gigaspeech-3.3m',
        ModelRole.vad => 'vad-silero-fp32',
        ModelRole.asr => kBundledDistilSmallEnId,
        ModelRole.tts => kBundledKokoroV1EnId,
        ModelRole.speaker => 'speaker-wespeaker-campplus-en',
        ModelRole.llm => null,
      };

  Future<void> _refreshInventory() async {
    try {
      final results = await Future.wait<Object>([
        _store.listFiles(),
        _store.listInstalledCatalogIds(),
      ]);
      final files = results[0] as Map<ModelRole, List<FileSystemEntity>>;
      final installed = results[1] as Set<String>;
      _fileSizeFutures.clear();
      if (!mounted) return;
      setState(() {
        _files = files;
        _installedIds = installed;
        _loadingInventory = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _loadingInventory = false);
      _setStatus('Model inventory failed: $error', isError: true);
    }
  }

  Future<void> _loadConfiguration({bool forceRefresh = false}) async {
    try {
      final value = await _prefs.read(forceRefresh: forceRefresh);
      if (!mounted) return;
      setState(() => _config = value);
      final warn = _prefs.lastStorageWarning;
      if (warn != null && _status == null) {
        _setStatus(warn, isError: false);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _config = const LocalRuntimeConfig());
      _setStatus('Using default local runtime settings ($error).', isError: true);
    }
  }

  Future<void> _loadSelectedModels({bool forceRefresh = false}) async {
    try {
      final llmPath = await _prefs.readSelectedModelPath(forceRefresh: forceRefresh);
      String? validLlmPath = llmPath;
      if (llmPath != null && !await File(llmPath).exists()) {
        await _prefs.clearSelectedModelPath();
        validLlmPath = null;
        _setStatus('Previously selected local LLM file was missing and cleared.', isError: true);
      }
      final roleSelections = <ModelRole, String?>{};
      for (final role in ModelRole.values) {
        if (role == ModelRole.llm) continue;
        roleSelections[role] = await _prefs.readSelectedRoleModel(role, forceRefresh: forceRefresh);
      }
      if (!mounted) return;
      setState(() {
        _selectedModelPath = validLlmPath;
        _selectedRoleIds
          ..clear()
          ..addAll(roleSelections);
      });
    } catch (error) {
      _setStatus('Could not restore selected models: $error', isError: true);
    }
  }

  Future<void> _loadDeviceSnapshot() async {
    try {
      final value = await AndroidBridge()
          .getDeviceInfo()
          .timeout(const Duration(seconds: 5));
      if (mounted) {
        setState(() {
          _device = value;
          _loadingDevice = false;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _loadingDevice = false);
      _setStatus('Device resource information unavailable: $error', isError: true);
    }
  }

  Future<void> _saveConfig(LocalRuntimeConfig value) async {
    setState(() => _savingConfig = true);
    try {
      final validated = value.validated();
      await _prefs.save(validated);
      if (mounted) setState(() => _config = validated);
      _setStatus('Local runtime preferences saved on this device.');
    } catch (error) {
      _setStatus('Preference save failed: $error', isError: true);
    } finally {
      if (mounted) setState(() => _savingConfig = false);
    }
  }

  Future<void> _verifyOrRestoreBundled() async {
    _setStatus('Checking & restoring bundled offline models from APK…');
    await BundledModelBootstrapper.ensureInstalledInBackground();
    await _loadAll(forcePrefsRefresh: true);
    final setup = BundledModelBootstrapper.state.value;
    if (setup.error != null) {
      _setStatus(setup.error!, isError: true);
    } else if (setup.installed) {
      _setStatus('All bundled offline models are verified and ready.');
    }
  }

  Future<void> _importLocalModelSheet() async {
    if (_importingLocal || _workingPath != null) return;
    final role = await showModalBottomSheet<ModelRole>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Import local model file',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              const Text(
                'Pick a local file from device storage. NORYX copies it privately and verifies SHA-256.',
                style: TextStyle(fontSize: 12, color: NoryxTheme.muted),
              ),
              const SizedBox(height: 12),
              ListTile(
                leading: const Icon(Icons.memory_outlined, color: NoryxTheme.cyan),
                title: const Text('Local Language Model (.gguf)'),
                subtitle: const Text('Qwen, Llama, or custom NORYX finetuned GGUF'),
                onTap: () => Navigator.pop(sheetContext, ModelRole.llm),
              ),
              ListTile(
                leading: const Icon(Icons.record_voice_over_outlined, color: NoryxTheme.goldInk),
                title: const Text('Owner Voice Model (.onnx)'),
                subtitle: const Text('Single speaker-embedding ONNX file'),
                onTap: () => Navigator.pop(sheetContext, ModelRole.speaker),
              ),
              ListTile(
                leading: const Icon(Icons.graphic_eq_outlined, color: NoryxTheme.success),
                title: const Text('Voice Activity Detection (.onnx)'),
                subtitle: const Text('Silero VAD ONNX file'),
                onTap: () => Navigator.pop(sheetContext, ModelRole.vad),
              ),
              ListTile(
                leading: const Icon(Icons.hearing_outlined, color: NoryxTheme.ink),
                title: const Text('Wake-word Pack (5 files)'),
                subtitle: const Text('encoder, decoder, joiner, tokens.txt, keywords.txt'),
                onTap: () => Navigator.pop(sheetContext, ModelRole.kws),
              ),
            ],
          ),
        ),
      ),
    );
    if (role == null || !mounted) return;
    await _importForRole(role);
  }

  Future<void> _importForRole(ModelRole role) async {
    setState(() => _importingLocal = true);
    try {
      final records = await _store.importFiles(role);
      if (records.isEmpty) {
        _setStatus('Import cancelled.');
        return;
      }
      await _refreshInventory();
      if (role == ModelRole.llm) {
        final gguf = records
            .where((r) => r.name.toLowerCase().endsWith('.gguf'))
            .firstOrNull;
        if (gguf != null) {
          final file = File(gguf.path);
          await _connectExistingGguf(file, displayName: gguf.name);
          return;
        }
      }
      _setStatus('Imported ${records.length} file(s) for ${role.label} offline.');
    } catch (error) {
      _setStatus('Local import failed: $error', isError: true);
    } finally {
      if (mounted) setState(() => _importingLocal = false);
    }
  }

  Future<void> _loadIntoRam(File file, {String? displayName}) async {
    final label = displayName ?? p.basename(file.path);
    setState(() => _workingPath = file.path);
    _setStatus('Loading "$label" into RAM…');
    try {
      if (!await _store.verifyImportedFile(ModelRole.llm, file)) {
        await _store.registerBundledModels(prefs: _prefs);
        if (!await _store.verifyImportedFile(ModelRole.llm, file)) {
          throw StateError(
            'SHA-256 integrity check failed. Restore bundled models or re-import this file.',
          );
        }
      }
      final report = await _llm.load(file.path, config: _config);
      await _prefs.selectModelPath(file.path);
      if (!mounted) return;
      setState(() {
        _selectedModelPath = file.path;
        _metadata[file.path] = report.metadata;
        _assessments[file.path] = report.assessment;
      });
      _setStatus(
        'Loaded "$label" into RAM (${report.loadDurationMs} ms · ${report.cpuThreads} CPU threads). Ready for offline Assistant.',
      );
    } catch (error) {
      _setStatus('Could not load "$label": $error', isError: true);
    } finally {
      if (mounted) setState(() => _workingPath = null);
    }
  }

  Future<void> _clearSelectedLlm() async {
    setState(() => _workingPath = _selectedModelPath ?? _llm.activePath ?? 'selection');
    try {
      await _llm.unload();
      await _prefs.clearSelectedModelPath();
      if (mounted) setState(() => _selectedModelPath = null);
      _setStatus('Disconnected local LLM. File remains on disk; tap Connect or Load anytime.');
    } catch (error) {
      _setStatus('Could not disconnect local LLM: $error', isError: true);
    } finally {
      if (mounted) setState(() => _workingPath = null);
    }
  }

  Future<void> _inspectGguf(File file) async {
    final path = file.path;
    setState(() => _workingPath = path);
    _setStatus('Reading GGUF metadata without loading tensor weights…');
    try {
      if (!await _store.verifyImportedFile(ModelRole.llm, file)) {
        await _store.registerBundledModels(prefs: _prefs);
        if (!await _store.verifyImportedFile(ModelRole.llm, file)) {
          throw StateError('SHA-256 manifest check failed. Restore or re-import this model.');
        }
      }
      final metadata = await GgufInspector.inspect(file);
      DeviceSnapshot? device;
      RuntimeBudgetAssessment? assessment;
      var msg = 'GGUF header verified offline.';
      try {
        device = await AndroidBridge().getDeviceInfo();
        assessment = LocalRuntimePolicy.assess(
          device: device,
          metadata: metadata,
          contextSize: _config.contextSize,
        );
        msg = assessment.accepted
            ? 'GGUF verified & RAM admission PASSED. Ready to load offline.'
            : 'GGUF verified, but RAM admission is blocked right now: ${assessment.reason}';
      } catch (e) {
        msg = 'GGUF verified offline; live Android telemetry unavailable (${e.runtimeType}).';
      }
      if (!mounted) return;
      setState(() {
        _device = device ?? _device;
        _metadata[path] = metadata;
        if (assessment != null) {
          _assessments[path] = assessment;
        } else {
          _assessments.remove(path);
        }
      });
      _setStatus(msg, isError: assessment != null && !assessment.accepted);
    } catch (error) {
      _setStatus('Model inspection failed: $error', isError: true);
    } finally {
      if (mounted) setState(() => _workingPath = null);
    }
  }

  Future<void> _connectExistingGguf(File file, {String? displayName}) async {
    setState(() => _workingPath = file.path);
    _setStatus('Verifying ${displayName ?? p.basename(file.path)} and connecting…');
    try {
      if (!await _store.verifyImportedFile(ModelRole.llm, file)) {
        await _store.registerBundledModels(prefs: _prefs);
        if (!await _store.verifyImportedFile(ModelRole.llm, file)) {
          throw StateError('SHA-256 integrity check failed. Restore or re-import this model.');
        }
      }
      final metadata = await GgufInspector.inspect(file);
      final config = _config;
      if (metadata.tensorCount <= 0) {
        throw StateError('This GGUF contains no tensors.');
      }
      if (metadata.contextLength == null || metadata.contextLength! < config.contextSize) {
        throw StateError(
          'Model context (${metadata.contextLength ?? 'unknown'}) is below your configured ${config.contextSize}-token window. Lower context size below.',
        );
      }
      if (metadata.estimateKvCacheBytes(config.contextSize) == null) {
        throw StateError('Insufficient GGUF attention metadata for KV-cache safety estimate.');
      }
      if (_llm.isLoaded && _llm.activePath != file.path) await _llm.unload();
      await _prefs.selectModelPath(file.path);
      if (!mounted) return;
      setState(() {
        _selectedModelPath = file.path;
        _metadata[file.path] = metadata;
      });
      _setStatus(
        'Connected "${displayName ?? p.basename(file.path)}" for offline reasoning. Tap Load to warm it in RAM or open Assistant.',
      );
    } catch (error) {
      _setStatus('Could not connect local model: $error', isError: true);
    } finally {
      if (mounted) setState(() => _workingPath = null);
    }
  }

  Future<void> _connectExistingRoleModel(ModelCatalogEntry entry) async {
    await _prefs.selectRoleModel(entry.role, entry.id);
    if (mounted) setState(() => _selectedRoleIds[entry.role] = entry.id);
    _setStatus('Selected "${entry.name}" (${entry.role.label}) offline.');
  }

  Future<void> _connectLocalVoiceModel(LocalBundledVoiceMetadata entry) async {
    await _prefs.selectRoleModel(entry.role, entry.id);
    if (mounted) setState(() => _selectedRoleIds[entry.role] = entry.id);
    _setStatus('Selected "${entry.name}" (${entry.role.label}) offline.');
  }

  Future<void> _deleteLocalVoiceModel(LocalBundledVoiceMetadata entry) async {
    setState(() => _workingPath = entry.id);
    try {
      await _store.deleteRolePackById(entry.role, entry.id);
      if (_selectedRoleIds[entry.role] == entry.id) {
        await _prefs.clearSelectedRoleModel(entry.role);
        _selectedRoleIds[entry.role] = null;
      }
      await _refreshInventory();
      _setStatus('Removed "${entry.name}" (${entry.role.label}).');
    } catch (error) {
      _setStatus('Could not remove "${entry.name}": $error', isError: true);
    } finally {
      if (mounted) setState(() => _workingPath = null);
    }
  }

  Future<void> _deleteGguf(File file, String label, {bool isBundled = false}) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(isBundled ? 'Remove bundled model?' : 'Delete local model?'),
        content: Text(
          isBundled
              ? 'Remove "$label" from private storage to save space? You can restore it anytime from this APK via Verify / Restore.'
              : 'Delete "$label" from private storage? This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _workingPath = file.path);
    try {
      if (_llm.activePath == file.path) await _llm.unload();
      if (_selectedModelPath == file.path) {
        await _prefs.clearSelectedModelPath();
        _selectedModelPath = null;
      }
      await _store.deleteGgufFile(p.basename(file.path));
      _metadata.remove(file.path);
      _assessments.remove(file.path);
      await _refreshInventory();
      _setStatus('Deleted "$label" from device storage.');
    } catch (error) {
      _setStatus('Could not delete "$label": $error', isError: true);
    } finally {
      if (mounted) setState(() => _workingPath = null);
    }
  }

  Future<void> _deleteRoleModel(ModelCatalogEntry entry) async {
    setState(() => _workingPath = entry.id);
    try {
      await _store.deleteRoleEntry(entry);
      if (_selectedRoleIds[entry.role] == entry.id) {
        await _prefs.clearSelectedRoleModel(entry.role);
        _selectedRoleIds[entry.role] = null;
      }
      await _refreshInventory();
      _setStatus('Removed "${entry.name}" (${entry.role.label}).');
    } catch (error) {
      _setStatus('Could not remove "${entry.name}": $error', isError: true);
    } finally {
      if (mounted) setState(() => _workingPath = null);
    }
  }

  Future<void> _unload() async {
    setState(() => _workingPath = _llm.activePath ?? 'runtime');
    try {
      await _llm.unload();
      _setStatus('Local model unloaded from RAM.');
    } catch (error) {
      _setStatus('Model unload reported an error: $error', isError: true);
    } finally {
      if (mounted) setState(() => _workingPath = null);
    }
  }

  File? _findLlmFileByName(String fileName) {
    final roleFiles = _files[ModelRole.llm] ?? const [];
    for (final entity in roleFiles.whereType<File>()) {
      if (p.basename(entity.path).toLowerCase() == fileName.toLowerCase()) {
        return entity;
      }
    }
    return null;
  }

  String _size(int bytes) => LocalRuntimePolicy.formatBytes(bytes);

  Future<int> _fileSize(File file) => _fileSizeFutures.putIfAbsent(file.path, file.length);

  @override
  Widget build(BuildContext context) {
    final config = _config;
    return ValueListenableBuilder<String?>(
      valueListenable: _llm.activePathListenable,
      builder: (context, activePath, _) => Scaffold(
        appBar: AppBar(
          title: const Text('Model manager'),
          actions: [
            IconButton(
              tooltip: 'Refresh inventory',
              onPressed: () => _loadAll(forcePrefsRefresh: true),
              icon: const Icon(Icons.refresh),
            ),
            if (_llm.isLoaded)
              IconButton(
                tooltip: 'Unload model from RAM',
                onPressed: _unload,
                icon: const Icon(Icons.eject),
              ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_loadingInventory) ...[
              const LinearProgressIndicator(minHeight: 2),
              const SizedBox(height: 10),
            ],
            _bundledStatusCard(),
            const SizedBox(height: 12),
            if (_status != null) ...[
              _statusBanner(_status!, isError: _statusIsError),
              const SizedBox(height: 12),
            ],
            _connectedSummaryCard(activePath),
            const SizedBox(height: 12),
            _llmLocalCard(activePath),
            const SizedBox(height: 12),
            _roleSectionCard(
              role: ModelRole.kws,
              badge: 'COLD-ROBUST KWS',
              badgeColor: NoryxTheme.success,
              subtitle:
                  'Zipformer2 GigaSpeech 3.3M with 23 verified "HEY NORYX" variants including cold/blocked-nose shifts. Runs locally in Security Centre & Home.',
            ),
            const SizedBox(height: 12),
            _roleSectionCard(
              role: ModelRole.speaker,
              badge: 'PERSONALIZATION ONLY',
              badgeColor: NoryxTheme.goldInk,
              subtitle:
                  'WeSpeaker CAM++ for 5-sample owner voice matching (Android Keystore encrypted). Personalization only — NEVER authorizes actions.',
            ),
            const SizedBox(height: 12),
            _roleSectionCard(
              role: ModelRole.asr,
              badge: 'DISTIL-SMALL + MOONSHINE',
              badgeColor: NoryxTheme.success,
              subtitle:
                  'Whisper Distil-Small EN is default (16.76% real Indian-accent WER, 13.45% noisy, 4.33% clean). Switch to Moonshine Base EN for faster clean-room replies.',
            ),
            const SizedBox(height: 12),
            _roleSectionCard(
              role: ModelRole.vad,
              badge: 'SILERO VAD',
              badgeColor: NoryxTheme.success,
              subtitle:
                  'Strips silence & background noise locally inside the ASR worker before decoding.',
            ),
            const SizedBox(height: 12),
            _roleSectionCard(
              role: ModelRole.tts,
              badge: 'KOKORO V1.0 EN',
              badgeColor: NoryxTheme.success,
              subtitle:
                  'Kokoro v1.0 INT8 natural neural voice (af_heart, 1.08×, 3 threads, tight sentence chunking) is default ON. Optional fast offline device voice is below.',
            ),
            const SizedBox(height: 12),
            _resourceCard(),
            const SizedBox(height: 12),
            _runtimeCard(config),
            const SizedBox(height: 12),
            _safetyBoundariesCard(),
          ],
        ),
      ),
    );
  }

  Widget _bundledStatusCard() => ValueListenableBuilder<BundledModelSetupState>(
        valueListenable: BundledModelBootstrapper.state,
        builder: (_, setup, _) {
          final isError = setup.error != null && setup.error!.isNotEmpty;
          final pct = setup.progressFraction;
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        setup.installed
                            ? Icons.offline_pin_outlined
                            : isError
                                ? Icons.error_outline
                                : Icons.inventory_2_outlined,
                        size: 18,
                        color: setup.installed
                            ? NoryxTheme.success
                            : isError
                                ? NoryxTheme.danger
                                : NoryxTheme.cyan,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          setup.installing
                              ? 'INSTALLING BUNDLED OFFLINE MODELS'
                              : setup.installed
                                  ? 'BUNDLED OFFLINE MODELS READY'
                                  : isError
                                      ? 'BUNDLED MODEL SETUP ISSUE'
                                      : 'BUNDLED OFFLINE MODELS',
                          style: TextStyle(
                            fontSize: 10,
                            letterSpacing: 1.1,
                            fontWeight: FontWeight.w800,
                            color: setup.installed
                                ? NoryxTheme.success
                                : isError
                                    ? NoryxTheme.danger
                                    : NoryxTheme.cyan,
                          ),
                        ),
                      ),
                      if (setup.installed && !setup.installing)
                        _miniChip('100% OFFLINE', NoryxTheme.success),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (setup.installing) ...[
                    LinearProgressIndicator(value: pct, minHeight: 3),
                    const SizedBox(height: 6),
                    Text(
                      setup.totalBytes > 0
                          ? '${_size(setup.progressBytes)} / ${_size(setup.totalBytes)} (${((pct ?? 0) * 100).toStringAsFixed(0)}%)${setup.currentModel.isNotEmpty ? " · ${setup.currentModel}" : ""}'
                          : 'Copying verified models from APK…',
                      style: const TextStyle(color: NoryxTheme.muted, fontSize: 11),
                    ),
                  ] else if (isError) ...[
                    Text(
                      setup.error!,
                      style: const TextStyle(color: NoryxTheme.danger, fontSize: 11),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _verifyOrRestoreBundled,
                      icon: const Icon(Icons.refresh, size: 16),
                      label: const Text('Retry setup'),
                    ),
                  ] else ...[
                    Text(
                      setup.installed
                          ? 'All ${setup.modelCount > 0 ? setup.modelCount : 7} verified offline models are installed from this APK. Zero remote downloads needed.'
                          : 'Core offline speech, wake-word, voice, and 27-intent LLM weights are bundled inside this APK and install automatically on first launch.',
                      style: const TextStyle(color: NoryxTheme.inkSecondary, fontSize: 11, height: 1.35),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        OutlinedButton.icon(
                          onPressed: _verifyOrRestoreBundled,
                          icon: const Icon(Icons.verified_outlined, size: 16),
                          label: const Text('Verify / Restore Bundled'),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      );

  Widget _statusBanner(String text, {required bool isError}) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isError ? Colors.red.withValues(alpha: 0.14) : NoryxTheme.surfaceAlt,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isError ? Colors.redAccent.withValues(alpha: 0.6) : NoryxTheme.cyan.withValues(alpha: 0.4),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              isError ? Icons.error_outline : Icons.check_circle_outline,
              color: isError ? Colors.redAccent : NoryxTheme.cyan,
              size: 18,
            ),
            const SizedBox(width: 10),
            Expanded(child: SelectableText(text, style: const TextStyle(height: 1.4, fontSize: 12))),
          ],
        ),
      );

  Widget _connectedSummaryCard(String? activePath) {
    final connectedLlmName = _selectedModelPath == null ? null : p.basename(_selectedModelPath!);
    final inMemory = activePath != null;
    final hasKws = _installedIds.any((id) => id.startsWith('kws-')) ||
        _installedIds.contains('__kws_active_custom__');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'CONNECTED MODELS',
              style: TextStyle(color: NoryxTheme.cyan, fontSize: 10, letterSpacing: 1.2, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  connectedLlmName != null ? Icons.check_circle : Icons.radio_button_unchecked,
                  color: connectedLlmName != null ? NoryxTheme.success : NoryxTheme.inkTertiary,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        connectedLlmName ?? 'No Local LLM connected yet',
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
                      ),
                      Text(
                        connectedLlmName == null
                            ? 'Tap Load on the bundled NORYX Qwen2.5 0.5B model or import a local GGUF below.'
                            : inMemory
                                ? 'Loaded · Ready in RAM for offline inference.'
                                : 'Connected on demand (0 MB RAM while idle; auto-loads in Assistant).',
                        style: const TextStyle(color: NoryxTheme.muted, fontSize: 10),
                      ),
                    ],
                  ),
                ),
                if (connectedLlmName != null)
                  TextButton(
                    onPressed: _workingPath == null ? _clearSelectedLlm : null,
                    child: const Text('Disconnect'),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Wake word: ${hasKws ? "Ready" : "Pending"}  ·  '
              'Speaker: ${_selectedRoleIds[ModelRole.speaker] ?? "Pending"}  ·  '
              'ASR: ${_selectedRoleIds[ModelRole.asr] ?? "Pending"}  ·  '
              'VAD: ${_selectedRoleIds[ModelRole.vad] ?? "Pending"}  ·  '
              'TTS: ${_selectedRoleIds[ModelRole.tts] ?? "Pending"}',
              style: const TextStyle(color: NoryxTheme.muted, fontSize: 10, height: 1.35),
            ),
          ],
        ),
      ),
    );
  }

  Widget _llmLocalCard(String? activePath) {
    final bundledFile = _findLlmFileByName(kFinetunedLocalModelFileName);
    final extraGgufs = (_files[ModelRole.llm] ?? const [])
        .whereType<File>()
        .where((f) =>
            f.path.toLowerCase().endsWith('.gguf') &&
            p.basename(f.path).toLowerCase() != kFinetunedLocalModelFileName.toLowerCase())
        .toList();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _sectionHeader(
              'LOCAL LANGUAGE MODEL (LLM)',
              badge: 'OFFLINE GGUF',
              badgeColor: NoryxTheme.success,
            ),
            const SizedBox(height: 6),
            const Text(
              'Load the bundled 27-intent NORYX model straight into RAM, or import any local .gguf / .onnx file from your phone.',
              style: TextStyle(color: NoryxTheme.muted, fontSize: 11, height: 1.35),
            ),
            const SizedBox(height: 10),
            _bundledFinetunedLlmTile(bundledFile, activePath),
            for (final file in extraGgufs) _localGgufTile(file, activePath),
            const SizedBox(height: 4),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: _importingLocal || _workingPath != null
                    ? null
                    : _importLocalModelSheet,
                icon: const Icon(Icons.folder_open_outlined, size: 18),
                label: Text(
                  _importingLocal
                      ? 'Importing local file…'
                      : 'Import Local Model (.gguf / .onnx)',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bundledFinetunedLlmTile(File? file, String? activePath) {
    final exists = file != null;
    final isConnected = exists &&
        _selectedModelPath != null &&
        p.normalize(_selectedModelPath!) == p.normalize(file.path);
    final isLoaded = exists &&
        activePath != null &&
        p.normalize(activePath) == p.normalize(file.path);
    final isBusyHere = exists && _workingPath == file.path;
    final metadata = exists ? _metadata[file.path] : null;
    final assessment = exists ? _assessments[file.path] : null;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: NoryxTheme.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: (isLoaded || isConnected)
            ? Border.all(color: NoryxTheme.success.withValues(alpha: 0.45))
            : Border.all(color: NoryxTheme.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  kFinetunedLocalModelName,
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                ),
              ),
              if (isLoaded)
                _miniChip('LOADED · READY', NoryxTheme.success)
              else if (isConnected)
                _miniChip('CONNECTED', NoryxTheme.success)
              else if (exists)
                _miniChip('INSTALLED', NoryxTheme.ink)
              else
                _miniChip('PENDING', NoryxTheme.warning),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              _miniChip('27-INTENT FINETUNED', NoryxTheme.cyan),
              _miniChip('BUNDLED OFFLINE', NoryxTheme.ink),
              if (exists) _miniChip('SHA-256 VERIFIED', NoryxTheme.success),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${_size(kFinetunedLocalModelSizeBytes)} · English · Hindi · Hinglish · Marathi',
            style: const TextStyle(color: NoryxTheme.muted, fontSize: 10),
          ),
          if (_device != null) ...[
            const SizedBox(height: 4),
            Text(
              _finetunedFitLabel(_device!),
              style: const TextStyle(color: NoryxTheme.cyan, fontSize: 10, fontWeight: FontWeight.w700),
            ),
          ],
          const SizedBox(height: 4),
          const Text(
            'Bundled 27-intent JSON router + UI-agent GGUF. Confirmation and safety gates remain hard-enforced by ActionSecurityService.',
            style: TextStyle(color: NoryxTheme.inkSecondary, fontSize: 11, height: 1.3),
          ),
          if (metadata != null) ...[
            const SizedBox(height: 6),
            _ReportLine(
              'GGUF',
              'v${metadata.version} · ${metadata.architecture ?? "?"} · ${metadata.quantizationLabel} · ctx ${metadata.contextLength ?? "?"}',
            ),
          ],
          if (assessment != null) ...[
            const SizedBox(height: 4),
            Text(
              assessment.accepted ? 'RAM check: PASS' : 'RAM check: BLOCKED (${assessment.reason})',
              style: TextStyle(
                color: assessment.accepted ? NoryxTheme.success : NoryxTheme.warning,
                fontSize: 10,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
          if (isBusyHere) ...[
            const SizedBox(height: 8),
            const LinearProgressIndicator(minHeight: 2),
          ],
          const SizedBox(height: 8),
          if (!exists)
            OutlinedButton.icon(
              onPressed: _workingPath != null ? null : _verifyOrRestoreBundled,
              icon: const Icon(Icons.inventory_2_outlined, size: 16),
              label: const Text('Install from APK'),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (isLoaded)
                  FilledButton.tonalIcon(
                    onPressed: _workingPath != null ? null : _unload,
                    icon: const Icon(Icons.eject, size: 16),
                    label: const Text('Unload'),
                  )
                else
                  FilledButton.icon(
                    onPressed: _workingPath != null
                        ? null
                        : () => _loadIntoRam(file, displayName: kFinetunedLocalModelName),
                    icon: const Icon(Icons.play_arrow_rounded, size: 16),
                    label: const Text('Load'),
                  ),
                if (!isConnected)
                  OutlinedButton.icon(
                    onPressed: _workingPath != null
                        ? null
                        : () => _connectExistingGguf(file, displayName: kFinetunedLocalModelName),
                    icon: const Icon(Icons.offline_bolt_outlined, size: 16),
                    label: const Text('Connect'),
                  )
                else
                  OutlinedButton.icon(
                    onPressed: _workingPath != null ? null : _clearSelectedLlm,
                    icon: const Icon(Icons.link_off, size: 16),
                    label: const Text('Disconnect'),
                  ),
                OutlinedButton.icon(
                  onPressed: _workingPath != null ? null : () => _inspectGguf(file),
                  icon: const Icon(Icons.fact_check_outlined, size: 16),
                  label: const Text('Inspect'),
                ),
                TextButton.icon(
                  onPressed: _workingPath != null
                      ? null
                      : () => _deleteGguf(file, kFinetunedLocalModelName, isBundled: true),
                  icon: const Icon(Icons.delete_outline, size: 16, color: Colors.redAccent),
                  label: const Text('Delete', style: TextStyle(color: Colors.redAccent)),
                ),
              ],
            ),
        ],
      ),
    );
  }

  String _finetunedFitLabel(DeviceSnapshot device) {
    const minReserve = 1280 * 1024 * 1024;
    final twentyPct = (device.totalRamBytes * 0.20).ceil();
    final reserve = twentyPct > minReserve ? twentyPct : minReserve;
    final usable = device.availableRamBytes > 0 ? device.availableRamBytes - reserve : 0;
    const peak = kFinetunedLocalModelEstimatedPeakRamBytes;
    final peakGiB = (peak / (1024 * 1024 * 1024)).toStringAsFixed(1);
    if (device.availableRamBytes > 0 && peak > usable) {
      final needGiB = ((peak + reserve) / (1024 * 1024 * 1024)).toStringAsFixed(1);
      return 'Needs ~$needGiB GiB free RAM (close apps first)';
    }
    return 'Ultra-light · Ready now (~$peakGiB GiB peak)';
  }

  Widget _localGgufTile(File file, String? activePath) {
    final name = p.basename(file.path);
    final isConnected = _selectedModelPath != null &&
        p.normalize(_selectedModelPath!) == p.normalize(file.path);
    final isLoaded = activePath != null &&
        p.normalize(activePath) == p.normalize(file.path);
    final isBusyHere = _workingPath == file.path;
    final metadata = _metadata[file.path];

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: NoryxTheme.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: (isLoaded || isConnected)
            ? Border.all(color: NoryxTheme.success.withValues(alpha: 0.45))
            : Border.all(color: NoryxTheme.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12))),
              _miniChip(
                isLoaded
                    ? 'LOADED · READY'
                    : isConnected
                        ? 'CONNECTED'
                        : 'LOCAL IMPORT',
                (isLoaded || isConnected) ? NoryxTheme.success : NoryxTheme.ink,
              ),
            ],
          ),
          const SizedBox(height: 4),
          FutureBuilder<int>(
            future: _fileSize(file),
            builder: (context, snap) => Text(
              snap.hasData ? '${_size(snap.data!)} · Local GGUF' : 'Reading size…',
              style: const TextStyle(color: NoryxTheme.muted, fontSize: 10),
            ),
          ),
          if (metadata != null) ...[
            const SizedBox(height: 4),
            _ReportLine(
              'GGUF',
              'v${metadata.version} · ${metadata.architecture ?? "?"} · ${metadata.quantizationLabel} · ctx ${metadata.contextLength ?? "?"}',
            ),
          ],
          if (isBusyHere) ...[
            const SizedBox(height: 6),
            const LinearProgressIndicator(minHeight: 2),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (isLoaded)
                FilledButton.tonalIcon(
                  onPressed: _workingPath != null ? null : _unload,
                  icon: const Icon(Icons.eject, size: 16),
                  label: const Text('Unload'),
                )
              else
                FilledButton.icon(
                  onPressed: _workingPath != null ? null : () => _loadIntoRam(file),
                  icon: const Icon(Icons.play_arrow_rounded, size: 16),
                  label: const Text('Load'),
                ),
              if (!isConnected)
                OutlinedButton.icon(
                  onPressed: _workingPath != null ? null : () => _connectExistingGguf(file),
                  icon: const Icon(Icons.offline_bolt_outlined, size: 16),
                  label: const Text('Connect'),
                ),
              OutlinedButton.icon(
                onPressed: _workingPath != null ? null : () => _inspectGguf(file),
                icon: const Icon(Icons.fact_check_outlined, size: 16),
                label: const Text('Inspect'),
              ),
              TextButton.icon(
                onPressed: _workingPath != null ? null : () => _deleteGguf(file, name),
                icon: const Icon(Icons.delete_outline, size: 16, color: Colors.redAccent),
                label: const Text('Delete', style: TextStyle(color: Colors.redAccent)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _roleSectionCard({
    required ModelRole role,
    required String badge,
    required Color badgeColor,
    required String subtitle,
  }) {
    final localVoiceEntries = localBundledVoiceEntriesForRole(role);
    final entries = catalogEntriesForRole(role)
        .where((e) =>
            BundledModelBootstrapper.bundledModelIds.contains(e.id) ||
            _installedIds.contains(e.id))
        .toList(growable: false);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _sectionHeader(role.label.toUpperCase(), badge: badge, badgeColor: badgeColor),
            const SizedBox(height: 6),
            Text(subtitle, style: const TextStyle(color: NoryxTheme.muted, fontSize: 11, height: 1.35)),
            if (role == ModelRole.tts) ...[
              const SizedBox(height: 10),
              ValueListenableBuilder<bool>(
                valueListenable: NoryxTtsService.instance.fastDeviceTts,
                builder: (_, fastEnabled, _) => Container(
                  decoration: BoxDecoration(
                    color: NoryxTheme.surfaceAlt,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: fastEnabled
                          ? NoryxTheme.success.withValues(alpha: 0.45)
                          : NoryxTheme.hairline,
                    ),
                  ),
                  child: SwitchListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                    title: const Text(
                      'Fast offline device voice (less natural, faster)',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                    subtitle: const Text(
                      'Off by default so Kokoro v1.0 natural neural voice speaks. Turn on only if you prefer instant robotic offline Android speech (no network voices).',
                      style: TextStyle(fontSize: 10, color: NoryxTheme.muted, height: 1.3),
                    ),
                    value: fastEnabled,
                    onChanged: (v) async {
                      await _prefs.saveFastDeviceTts(v);
                      NoryxTtsService.instance.fastDeviceTts.value = v;
                      if (v) {
                        unawaited(NoryxTtsService.instance.releaseIdleModels());
                      }
                      if (mounted) {
                        _setStatus(
                          v
                              ? 'Fast offline device voice enabled (no network voices; Kokoro kept as fallback).'
                              : 'Kokoro v1.0 natural neural voice enabled (${NoryxTtsService.voiceOptionForSid(NoryxTtsService.instance.kokoroSpeakerId.value).label}).',
                        );
                      }
                    },
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            if (localVoiceEntries.isEmpty && entries.isEmpty)
              const Text(
                'No local model installed for this role yet. Tap Verify / Restore Bundled above or import a local file.',
                style: TextStyle(color: NoryxTheme.muted, fontSize: 11),
              )
            else ...[
              for (final entry in localVoiceEntries) _localVoiceItemCard(entry),
              for (final entry in entries) _roleItemCard(entry),
            ],
          ],
        ),
      ),
    );
  }

  Widget _localVoiceItemCard(LocalBundledVoiceMetadata entry) {
    final isInstalled = _installedIds.contains(entry.id);
    final isConnected = isInstalled && _selectedRoleIds[entry.role] == entry.id;
    final isKokoroV1 = entry.id == kBundledKokoroV1EnId;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: NoryxTheme.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: isConnected
            ? Border.all(color: NoryxTheme.success.withValues(alpha: 0.45))
            : Border.all(color: NoryxTheme.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(entry.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              ),
              if (isConnected)
                _miniChip('ACTIVE', NoryxTheme.success)
              else if (isInstalled)
                _miniChip('INSTALLED', NoryxTheme.ink)
              else
                _miniChip('PENDING', NoryxTheme.warning),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${_size(entry.sizeBytes)} · ${entry.license} · ${entry.languages}',
            style: const TextStyle(color: NoryxTheme.muted, fontSize: 10),
          ),
          const SizedBox(height: 4),
          Text(entry.summary, style: const TextStyle(color: NoryxTheme.inkSecondary, fontSize: 11, height: 1.3)),
          if (isKokoroV1 && isConnected) ...[
            const SizedBox(height: 8),
            ValueListenableBuilder<int>(
              valueListenable: NoryxTtsService.instance.kokoroSpeakerId,
              builder: (_, activeSid, _) => Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final v in kKokoroVoiceOptions)
                    ChoiceChip(
                      label: Text(v.shortLabel, style: const TextStyle(fontSize: 11)),
                      selected: activeSid == v.sid,
                      onSelected: (_) async {
                        await NoryxTtsService.instance.setKokoroVoice(v.sid);
                        _setStatus('Voice set to Kokoro v1.0 ${v.label}.');
                      },
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 8),
          if (isConnected)
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _miniChip('SHA-256 VERIFIED · OFFLINE', NoryxTheme.success),
                TextButton.icon(
                  onPressed: _workingPath != null ? null : () => _deleteLocalVoiceModel(entry),
                  icon: const Icon(Icons.delete_outline, size: 16, color: Colors.redAccent),
                  label: const Text('Remove', style: TextStyle(color: Colors.redAccent)),
                ),
              ],
            )
          else if (isInstalled)
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                FilledButton.tonalIcon(
                  onPressed: _workingPath != null ? null : () => _connectLocalVoiceModel(entry),
                  icon: const Icon(Icons.offline_bolt_outlined, size: 16),
                  label: Text(entry.role == ModelRole.tts ? 'Use voice' : 'Select'),
                ),
                TextButton.icon(
                  onPressed: _workingPath != null ? null : () => _deleteLocalVoiceModel(entry),
                  icon: const Icon(Icons.delete_outline, size: 16, color: Colors.redAccent),
                  label: const Text('Remove', style: TextStyle(color: Colors.redAccent)),
                ),
              ],
            )
          else
            OutlinedButton.icon(
              onPressed: _workingPath != null ? null : _verifyOrRestoreBundled,
              icon: const Icon(Icons.inventory_2_outlined, size: 16),
              label: const Text('Restore from APK'),
            ),
        ],
      ),
    );
  }

  Widget _roleItemCard(ModelCatalogEntry entry) {
    final isInstalled = _installedIds.contains(entry.id);
    final isConnected = isInstalled &&
        (entry.role == ModelRole.kws || _selectedRoleIds[entry.role] == entry.id);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: NoryxTheme.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: isConnected
            ? Border.all(color: NoryxTheme.success.withValues(alpha: 0.45))
            : Border.all(color: NoryxTheme.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(entry.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              ),
              if (isConnected)
                _miniChip('ACTIVE', NoryxTheme.success)
              else if (isInstalled)
                _miniChip('INSTALLED', NoryxTheme.ink)
              else
                _miniChip('PENDING', NoryxTheme.warning),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${_size(entry.approxSizeBytes)} · ${entry.license} · ${entry.languages}',
            style: const TextStyle(color: NoryxTheme.muted, fontSize: 10),
          ),
          const SizedBox(height: 4),
          Text(entry.summary, style: const TextStyle(color: NoryxTheme.inkSecondary, fontSize: 11, height: 1.3)),
          const SizedBox(height: 8),
          if (isConnected)
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _miniChip(
                  entry.role == ModelRole.kws
                      ? 'READY IN SECURITY CENTRE'
                      : 'SHA-256 VERIFIED · OFFLINE',
                  NoryxTheme.success,
                ),
                TextButton.icon(
                  onPressed: _workingPath != null ? null : () => _deleteRoleModel(entry),
                  icon: const Icon(Icons.delete_outline, size: 16, color: Colors.redAccent),
                  label: const Text('Remove', style: TextStyle(color: Colors.redAccent)),
                ),
              ],
            )
          else if (isInstalled)
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                FilledButton.tonalIcon(
                  onPressed: _workingPath != null ? null : () => _connectExistingRoleModel(entry),
                  icon: const Icon(Icons.offline_bolt_outlined, size: 16),
                  label: Text(entry.role == ModelRole.tts ? 'Use voice' : 'Select'),
                ),
                TextButton.icon(
                  onPressed: _workingPath != null ? null : () => _deleteRoleModel(entry),
                  icon: const Icon(Icons.delete_outline, size: 16, color: Colors.redAccent),
                  label: const Text('Remove', style: TextStyle(color: Colors.redAccent)),
                ),
              ],
            )
          else
            OutlinedButton.icon(
              onPressed: _workingPath != null ? null : _verifyOrRestoreBundled,
              icon: const Icon(Icons.inventory_2_outlined, size: 16),
              label: const Text('Restore from APK'),
            ),
        ],
      ),
    );
  }

  Widget _sectionHeader(String title, {required String badge, required Color badgeColor}) => Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: const TextStyle(color: NoryxTheme.cyan, fontSize: 10, letterSpacing: 1.2, fontWeight: FontWeight.w800),
            ),
          ),
          _miniChip(badge, badgeColor),
        ],
      );

  Widget _miniChip(String label, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Text(
          label,
          style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 0.4),
        ),
      );

  Widget _runtimeCard(LocalRuntimeConfig config) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(children: [
                Icon(Icons.tune, color: NoryxTheme.cyan),
                SizedBox(width: 9),
                Expanded(
                  child: Text(
                    'LOCAL INFERENCE POLICY',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 1.0),
                  ),
                ),
              ]),
              const SizedBox(height: 8),
              const Text(
                'Conservative defaults. Preferences apply to the next model load.',
                style: TextStyle(color: NoryxTheme.muted, fontSize: 12),
              ),
              const SizedBox(height: 12),
              _settingDropdown<int>(
                label: 'Context window',
                value: config.contextSize,
                values: const [512, 1024, 2048, 4096],
                labelFor: (value) => '$value tokens',
                onChanged: (value) => _saveConfig(config.copyWith(contextSize: value)),
              ),
              _settingDropdown<int>(
                label: 'CPU threads',
                value: config.threadCount,
                values: const [0, 1, 2, 3, 4],
                labelFor: (value) => value == 0 ? 'Automatic (recommended)' : '$value threads',
                onChanged: (value) => _saveConfig(config.copyWith(threadCount: value)),
              ),
              _settingDropdown<int>(
                label: 'Maximum response tokens',
                value: config.maxTokens,
                values: const [128, 256, 384, 512],
                labelFor: (value) => '$value tokens',
                onChanged: (value) => _saveConfig(config.copyWith(maxTokens: value)),
              ),
              _settingDropdown<GpuMode>(
                label: 'Backend',
                value: config.gpuMode,
                values: const [GpuMode.cpuOnly],
                labelFor: (_) => 'CPU only (no Vulkan .so)',
                onChanged: (value) => _saveConfig(config.copyWith(gpuMode: value)),
              ),
              if (_savingConfig) const LinearProgressIndicator(minHeight: 2),
            ],
          ),
        ),
      );

  Widget _settingDropdown<T>({
    required String label,
    required T value,
    required List<T> values,
    required String Function(T) labelFor,
    required ValueChanged<T> onChanged,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          children: [
            Expanded(child: Text(label, style: const TextStyle(fontSize: 13))),
            const SizedBox(width: 12),
            DropdownButton<T>(
              value: value,
              items: values
                  .map((item) => DropdownMenuItem<T>(
                        value: item,
                        child: Text(labelFor(item), style: const TextStyle(fontSize: 12)),
                      ))
                  .toList(),
              onChanged: _savingConfig || _workingPath != null
                  ? null
                  : (item) {
                      if (item != null) onChanged(item);
                    },
            ),
          ],
        ),
      );

  Widget _safetyBoundariesCard() => const Card(
        child: Padding(
          padding: EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'SAFETY & PRIVACY RESTRICTIONS',
                style: TextStyle(color: NoryxTheme.cyan, fontSize: 10, letterSpacing: 1.2, fontWeight: FontWeight.w800),
              ),
              SizedBox(height: 6),
              Text(
                '• 100% offline APK bundle: zero remote model downloads, zero external mirrors, zero telemetry.\n'
                '• SHA-256 verified before install/load: tampered or truncated files are rejected atomically.\n'
                '• Model outputs never execute calls, SMS, emails, payments, or deletions directly — ActionSecurityService enforces confirmation.\n'
                '• Speaker matching is personalization only — never authentication or call authorization.\n'
                '• No silent Gemini cloud fallback while listening or running local commands.',
                style: TextStyle(color: NoryxTheme.inkSecondary, fontSize: 11, height: 1.45),
              ),
            ],
          ),
        ),
      );

  Widget _resourceCard() {
    final device = _device;
    if (device == null) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              if (_loadingDevice) ...[
                const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Text(
                  _loadingDevice
                      ? 'Reading device RAM, GPU, and thermal headroom…'
                      : 'System memory and thermal information unavailable. Model loading fails closed without live telemetry.',
                  style: const TextStyle(color: NoryxTheme.muted, height: 1.4, fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'HARDWARE & GPU BUDGET',
              style: TextStyle(color: NoryxTheme.cyan, fontSize: 10, letterSpacing: 1.2, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            _ReportLine('Device', '${device.manufacturer} ${device.model}'),
            _ReportLine('SoC', device.socModel),
            _ReportLine('ABIs', device.supportedAbis.join(', ')),
            _ReportLine('Process', device.is64BitProcess ? '64-bit arm64' : '32-bit or unverified'),
            _ReportLine('CPU threads', device.cpuCores.toString()),
            _ReportLine('System RAM', _size(device.totalRamBytes)),
            _ReportLine('Available RAM', _size(device.availableRamBytes)),
            _ReportLine('Low-mem threshold', _size(device.memoryThresholdBytes)),
            _ReportLine('Free storage', _size(device.freeStorageBytes)),
            _ReportLine('Battery', device.batteryPercent < 0 ? 'Unavailable' : '${device.batteryPercent}%'),
            _ReportLine('Thermal state', device.thermalStatus ?? 'Not exposed'),
            _ReportLine('OpenGL ES', device.glEsVersion ?? 'Not reported'),
            _ReportLine(
              'GPU Vulkan',
              device.vulkanHardwareLevel != null
                  ? 'Level ${device.vulkanHardwareLevel}${device.vulkanCompute ? " + compute" : ""} (CPU-only: libggml-vulkan not bundled)'
                  : 'Not reported (CPU-only)',
            ),
          ],
        ),
      ),
    );
  }
}

class _ReportLine extends StatelessWidget {
  const _ReportLine(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 112, child: Text(label, style: const TextStyle(color: NoryxTheme.muted, fontSize: 11))),
            Expanded(child: Text(value, style: const TextStyle(fontSize: 11))),
          ],
        ),
      );
}
