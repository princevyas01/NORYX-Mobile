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
  final _customUrlController = TextEditingController();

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
  String? _workingPath;
  String? _selectedModelPath;
  String? _status;
  bool _statusIsError = false;

  String? _downloadingModelId;
  String _downloadPhase = '';
  bool _cancelDownload = false;
  int _downloadReceivedBytes = 0;
  int _downloadTotalBytes = -1;

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  @override
  void dispose() {
    _customUrlController.dispose();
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

  /// If a role model is already on disk and nothing is selected yet,
  /// automatically reconnect it so Model Manager reflects reality. For LLM
  /// files, only auto-reconnect if secure storage recovered a corrupt key so an
  /// explicit user "Disconnect" is always respected.
  Future<void> _autoReconnectInstalledRolesIfUnset() async {
    var changed = false;
    for (final role in ModelRole.values) {
      if (role == ModelRole.llm) continue;
      if (_selectedRoleIds[role] != null) continue;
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
      for (final llm in kRecommendedGgufModels) {
        final file = _findLlmFileByName(llm.fileName);
        if (file != null) {
          _selectedModelPath = file.path;
          await _prefs.selectModelPath(file.path);
          changed = true;
          break;
        }
      }
    }
    if (changed && mounted) setState(() {});
  }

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

  Future<void> _clearSelectedLlm() async {
    setState(() => _workingPath = _selectedModelPath ?? _llm.activePath ?? 'selection');
    try {
      await _llm.unload();
      await _prefs.clearSelectedModelPath();
      if (mounted) setState(() => _selectedModelPath = null);
      _setStatus('Disconnected local LLM. File remains on disk; tap Connect to reuse it without re-downloading.');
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
        throw StateError('SHA-256 manifest check failed. Delete and re-download this model.');
      }
      final metadata = await GgufInspector.inspect(file);
      DeviceSnapshot? device;
      RuntimeBudgetAssessment? assessment;
      var msg = 'GGUF header verified offline.';
      try {
        device = await AndroidBridge().getDeviceInfo();
        final config = _config;
        assessment = LocalRuntimePolicy.assess(
          device: device,
          metadata: metadata,
          contextSize: config.contextSize,
        );
        msg = assessment.accepted
            ? 'GGUF verified & RAM admission PASSED. Ready for on-demand local reasoning.'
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
        throw StateError('SHA-256 integrity check failed. Delete and re-download this model.');
      }
      final metadata = await GgufInspector.inspect(file);
      final config = _config;
      if (metadata.tensorCount <= 0) {
        throw StateError('This GGUF contains no tensors.');
      }
      if (metadata.contextLength == null || metadata.contextLength! < config.contextSize) {
        throw StateError(
          'Model context (${metadata.contextLength ?? 'unknown'}) is below your configured ${config.contextSize}-token window. Lower context size above.',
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
        'Connected "${displayName ?? p.basename(file.path)}" for on-demand local reasoning (no re-download needed). Open Assistant to chat.',
      );
    } catch (error) {
      _setStatus('Could not connect local model: $error', isError: true);
    } finally {
      if (mounted) setState(() => _workingPath = null);
    }
  }

  Future<void> _downloadGguf({
    required String id,
    required String label,
    required String url,
    List<String> fallbackUrls = const [],
    required String fileName,
  }) async {
    if (_downloadingModelId != null || _workingPath != null) return;
    setState(() {
      _downloadingModelId = id;
      _downloadPhase = 'Downloading $label over HTTPS…';
      _cancelDownload = false;
      _downloadReceivedBytes = 0;
      _downloadTotalBytes = -1;
    });
    _setStatus('Downloading $label over HTTPS… Keep NORYX open until complete.');
    try {
      final record = await _store.downloadGgufFromUrl(
        url: url,
        fallbackUrls: fallbackUrls,
        fileName: fileName,
        isCancelled: () => _cancelDownload,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _downloadReceivedBytes = received;
            _downloadTotalBytes = total;
          });
        },
      );
      final file = File(record.path);
      final metadata = await GgufInspector.inspect(file);
      final config = _config;
      var autoConnected = false;
      if (metadata.tensorCount > 0 &&
          metadata.contextLength != null &&
          metadata.contextLength! >= config.contextSize &&
          metadata.estimateKvCacheBytes(config.contextSize) != null) {
        if (_llm.isLoaded && _llm.activePath != file.path) await _llm.unload();
        await _prefs.selectModelPath(file.path);
        autoConnected = true;
      }
      if (!mounted) return;
      setState(() {
        _metadata[file.path] = metadata;
        if (autoConnected) _selectedModelPath = file.path;
      });
      await _refreshInventory();
      _setStatus(
        autoConnected
            ? 'Downloaded, SHA-256 verified, and connected "$label". Open Assistant to use it.'
            : 'Downloaded "$label", but context (${metadata.contextLength}) did not match configured ${config.contextSize}. Lower context size and tap Connect.',
        isError: !autoConnected,
      );
    } catch (error) {
      _setStatus('Download failed for "$label": $error', isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _downloadingModelId = null;
          _downloadPhase = '';
          _cancelDownload = false;
        });
      }
    }
  }

  Future<void> _downloadRoleModel(ModelCatalogEntry entry) async {
    if (_downloadingModelId != null || _workingPath != null) return;
    setState(() {
      _downloadingModelId = entry.id;
      _downloadPhase = 'Connecting over HTTPS…';
      _cancelDownload = false;
      _downloadReceivedBytes = 0;
      _downloadTotalBytes = entry.approxSizeBytes;
    });
    _setStatus('Downloading ${entry.name} (${entry.role.label}) over HTTPS…');
    try {
      await _store.downloadRolePack(
        entry,
        isCancelled: () => _cancelDownload,
        onPhase: (phase) {
          if (mounted) setState(() => _downloadPhase = phase);
        },
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _downloadReceivedBytes = received;
            _downloadTotalBytes = total > 0 ? total : entry.approxSizeBytes;
          });
        },
      );
      await _prefs.selectRoleModel(entry.role, entry.id);
      if (mounted) setState(() => _selectedRoleIds[entry.role] = entry.id);
      await _refreshInventory();
      final runtimeNote = switch (entry.role) {
        ModelRole.kws => 'Auto-connected to Home → Arm Hey NORYX & Security Centre.',
        ModelRole.asr => 'Auto-connected (Moonshine / SenseVoice / Whisper offline).',
        ModelRole.speaker => 'Auto-connected for 5-sample owner voice enrollment in Security Centre.',
        ModelRole.tts => 'Auto-connected for neural voice replies with bundled lexicon.',
        ModelRole.vad => 'Auto-connected for Silero speech denoising before transcription.',
        ModelRole.llm => 'Auto-connected for on-demand local reasoning.',
      };
      _setStatus('Downloaded and connected "${entry.name}". $runtimeNote');
    } catch (error) {
      _setStatus('Download failed for "${entry.name}": $error', isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _downloadingModelId = null;
          _downloadPhase = '';
          _cancelDownload = false;
        });
      }
    }
  }

  Future<void> _connectExistingRoleModel(ModelCatalogEntry entry) async {
    await _prefs.selectRoleModel(entry.role, entry.id);
    if (mounted) setState(() => _selectedRoleIds[entry.role] = entry.id);
    _setStatus('Connected "${entry.name}" (${entry.role.label}) locally — no re-download needed.');
  }

  Future<void> _deleteGguf(File file, String label) async {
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
      _setStatus('Deleted "${entry.name}" (${entry.role.label}).');
    } catch (error) {
      _setStatus('Could not delete "${entry.name}": $error', isError: true);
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
            if (_status != null) ...[
              _statusBanner(_status!, isError: _statusIsError),
              const SizedBox(height: 12),
            ],
                  _connectedSummaryCard(activePath),
                  const SizedBox(height: 12),
                  _resourceCard(),
                  const SizedBox(height: 12),
                  _runtimeCard(config),
                  const SizedBox(height: 12),
                  _llmCatalogCard(),
                  const SizedBox(height: 12),
                  _roleCatalogCard(
                    role: ModelRole.kws,
                    badge: 'HEY NORYX LIVE',
                    badgeColor: NoryxTheme.success,
                    subtitle:
                        'Installs Zipformer2 + all 12 verified "HEY NORYX" phonetic variants from desktop j2.0. Auto-connects to Home → Arm Hey NORYX & Security Centre.',
                  ),
                  const SizedBox(height: 12),
                  _roleCatalogCard(
                    role: ModelRole.speaker,
                    badge: 'ENROLLMENT LIVE',
                    badgeColor: NoryxTheme.goldInk,
                    subtitle:
                        'Powers real 5-sample owner voice enrollment & cosine matching inside Security Centre (encrypted via Android Keystore). Personalization only — NEVER authorizes calls.',
                  ),
                  const SizedBox(height: 12),
                  _roleCatalogCard(
                    role: ModelRole.asr,
                    badge: 'MOONSHINE / WHISPER LIVE',
                    badgeColor: NoryxTheme.success,
                    subtitle:
                        'Moonshine Tiny EN (~28 MB) & SenseVoice INT8 give ultra-fast English commands. Whisper Tiny/Base handle Hindi, Marathi & Hinglish.',
                  ),
                  const SizedBox(height: 12),
                  _roleCatalogCard(
                    role: ModelRole.vad,
                    badge: 'SILERO VAD LIVE',
                    badgeColor: NoryxTheme.success,
                    subtitle:
                        'Strips background noise & silence locally inside the ASR worker before decoding so commands finish faster and cleaner.',
                  ),
                  const SizedBox(height: 12),
                  _roleCatalogCard(
                    role: ModelRole.tts,
                    badge: 'KOKORO + PIPER LIVE',
                    badgeColor: NoryxTheme.success,
                    subtitle:
                        'Offline neural voice playback with bundled verified lexicon-en-us.txt (Kokoro v0.19 & Piper). Includes strictly-offline Android voice fallback for immediate replies & Hindi text.',
                  ),
                  const SizedBox(height: 12),
                  _safetyBoundariesCard(),
                ],
              ),
      ),
    );
  }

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
                            ? 'Tap Download & Connect on Qwen2.5 0.5B below.'
                            : inMemory
                                ? 'Loaded in RAM right now for inference.'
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
              'Wake word: ${_installedIds.any((id) => id.startsWith("kws-")) || _installedIds.contains("__kws_active_custom__") ? "Connected" : "Not downloaded"}  ·  '
              'Speaker: ${_selectedRoleIds[ModelRole.speaker] ?? "Not downloaded"}  ·  '
              'ASR: ${_selectedRoleIds[ModelRole.asr] ?? "Not downloaded"}  ·  '
              'VAD: ${_selectedRoleIds[ModelRole.vad] ?? "Not downloaded"}  ·  '
              'TTS: ${_selectedRoleIds[ModelRole.tts] ?? "Not downloaded"}',
              style: const TextStyle(color: NoryxTheme.muted, fontSize: 10, height: 1.35),
            ),
          ],
        ),
      ),
    );
  }

  Widget _llmCatalogCard() {
    final device = _device;
    final busy = _downloadingModelId != null;
    final progress = _downloadTotalBytes > 0
        ? (_downloadReceivedBytes / _downloadTotalBytes).clamp(0.0, 1.0)
        : null;

    // Also show any custom downloaded GGUF files not in the built-in catalog.
    final catalogNames = kRecommendedGgufModels.map((m) => m.fileName.toLowerCase()).toSet();
    final extraGgufs = (_files[ModelRole.llm] ?? const [])
        .whereType<File>()
        .where((f) =>
            f.path.toLowerCase().endsWith('.gguf') &&
            !catalogNames.contains(p.basename(f.path).toLowerCase()))
        .toList();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _sectionHeader(
              'LOCAL LANGUAGE MODEL (LLM)',
              badge: 'CPU RUNTIME LIVE',
              badgeColor: NoryxTheme.success,
            ),
            const SizedBox(height: 6),
            const Text(
              'Explicit tap-to-download over HTTPS (Hugging Face + verified ModelScope fallback). Once downloaded, NORYX shows Connected and never asks you to re-download.',
              style: TextStyle(color: NoryxTheme.muted, fontSize: 11, height: 1.35),
            ),
            const SizedBox(height: 10),
            for (final item in kRecommendedGgufModels)
              _llmItemCard(item, device: device, busy: busy, progress: progress),
            for (final file in extraGgufs) _customGgufCard(file),
            const Divider(height: 16),
            const Text('Custom HTTPS GGUF link', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
            const SizedBox(height: 6),
            TextField(
              controller: _customUrlController,
              enabled: !busy,
              decoration: const InputDecoration(
                hintText: 'https://.../model.gguf',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            if (_downloadingModelId == 'custom')
              _progressRow(progress)
            else
              OutlinedButton.icon(
                onPressed: busy || _workingPath != null
                    ? null
                    : () {
                        final rawUrl = _customUrlController.text.trim();
                        final parsed = Uri.tryParse(rawUrl);
                        if (parsed == null || parsed.scheme != 'https' || parsed.pathSegments.isEmpty) {
                          _setStatus('Enter a valid https:// link ending in .gguf.', isError: true);
                          return;
                        }
                        final name = parsed.pathSegments.last.isNotEmpty
                            ? parsed.pathSegments.last
                            : 'custom-model.gguf';
                        _downloadGguf(
                          id: 'custom',
                          label: name,
                          url: rawUrl,
                          fileName: name.toLowerCase().endsWith('.gguf') ? name : '$name.gguf',
                        );
                      },
                icon: const Icon(Icons.link, size: 16),
                label: const Text('Download link & Connect'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _llmItemCard(
    RecommendedGgufModel item, {
    required DeviceSnapshot? device,
    required bool busy,
    required double? progress,
  }) {
    final existingFile = _findLlmFileByName(item.fileName);
    final isDownloaded = existingFile != null;
    final isConnected = isDownloaded &&
        _selectedModelPath != null &&
        p.normalize(_selectedModelPath!) == p.normalize(existingFile.path);
    final isDownloading = _downloadingModelId == item.id;
    final metadata = existingFile != null ? _metadata[existingFile.path] : null;
    final assessment = existingFile != null ? _assessments[existingFile.path] : null;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: NoryxTheme.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: isConnected
            ? Border.all(color: NoryxTheme.success.withValues(alpha: 0.45))
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(item.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              ),
              if (isConnected)
                _miniChip('CONNECTED', NoryxTheme.success)
              else if (isDownloaded)
                _miniChip('DOWNLOADED', NoryxTheme.ink),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${_size(item.approxSizeBytes)} · ${item.license} · ${item.languages}',
            style: const TextStyle(color: NoryxTheme.muted, fontSize: 10),
          ),
          if (device != null) ...[
            const SizedBox(height: 4),
            Text(
              item.fitLabel(
                totalRamBytes: device.totalRamBytes,
                availableRamBytes: device.availableRamBytes,
              ),
              style: const TextStyle(color: NoryxTheme.cyan, fontSize: 10, fontWeight: FontWeight.w700),
            ),
          ],
          const SizedBox(height: 4),
          Text(item.summary, style: const TextStyle(color: NoryxTheme.inkSecondary, fontSize: 11, height: 1.3)),
          if (metadata != null) ...[
            const SizedBox(height: 6),
            _ReportLine('GGUF', 'v${metadata.version} · ${metadata.architecture ?? "?"} · ${metadata.quantizationLabel} · ctx ${metadata.contextLength ?? "?"}'),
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
          const SizedBox(height: 8),
          if (isDownloading)
            _progressRow(progress)
          else if (isConnected)
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                OutlinedButton.icon(
                  onPressed: busy || _workingPath != null ? null : () => _inspectGguf(existingFile),
                  icon: const Icon(Icons.fact_check_outlined, size: 16),
                  label: const Text('Inspect'),
                ),
                OutlinedButton.icon(
                  onPressed: busy || _workingPath != null ? null : _clearSelectedLlm,
                  icon: const Icon(Icons.link_off, size: 16),
                  label: const Text('Disconnect'),
                ),
                TextButton.icon(
                  onPressed: busy || _workingPath != null ? null : () => _deleteGguf(existingFile, item.name),
                  icon: const Icon(Icons.delete_outline, size: 16, color: Colors.redAccent),
                  label: const Text('Delete', style: TextStyle(color: Colors.redAccent)),
                ),
              ],
            )
          else if (isDownloaded)
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                FilledButton.tonalIcon(
                  onPressed: busy || _workingPath != null
                      ? null
                      : () => _connectExistingGguf(existingFile, displayName: item.name),
                  icon: const Icon(Icons.offline_bolt_outlined, size: 16),
                  label: const Text('Connect'),
                ),
                OutlinedButton.icon(
                  onPressed: busy || _workingPath != null ? null : () => _inspectGguf(existingFile),
                  icon: const Icon(Icons.fact_check_outlined, size: 16),
                  label: const Text('Inspect'),
                ),
                TextButton.icon(
                  onPressed: busy || _workingPath != null ? null : () => _deleteGguf(existingFile, item.name),
                  icon: const Icon(Icons.delete_outline, size: 16, color: Colors.redAccent),
                  label: const Text('Delete', style: TextStyle(color: Colors.redAccent)),
                ),
              ],
            )
          else
            FilledButton.tonalIcon(
              onPressed: busy || _workingPath != null
                  ? null
                  : () => _downloadGguf(
                        id: item.id,
                        label: item.name,
                        url: item.downloadUrl,
                        fallbackUrls: item.fallbackUrls,
                        fileName: item.fileName,
                      ),
              icon: const Icon(Icons.download_outlined, size: 16),
              label: const Text('Download & Connect'),
            ),
        ],
      ),
    );
  }

  Widget _customGgufCard(File file) {
    final name = p.basename(file.path);
    final isConnected = _selectedModelPath != null &&
        p.normalize(_selectedModelPath!) == p.normalize(file.path);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: NoryxTheme.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: isConnected ? Border.all(color: NoryxTheme.success.withValues(alpha: 0.45)) : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12))),
              _miniChip(isConnected ? 'CONNECTED' : 'DOWNLOADED', isConnected ? NoryxTheme.success : NoryxTheme.ink),
            ],
          ),
          FutureBuilder<int>(
            future: _fileSize(file),
            builder: (context, snap) => Text(
              snap.hasData ? _size(snap.data!) : 'Reading size…',
              style: const TextStyle(color: NoryxTheme.muted, fontSize: 10),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              if (!isConnected)
                FilledButton.tonalIcon(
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

  Widget _roleCatalogCard({
    required ModelRole role,
    required String badge,
    required Color badgeColor,
    required String subtitle,
  }) {
    final entries = catalogEntriesForRole(role);
    final busy = _downloadingModelId != null;
    final progress = _downloadTotalBytes > 0
        ? (_downloadReceivedBytes / _downloadTotalBytes).clamp(0.0, 1.0)
        : null;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _sectionHeader(role.label.toUpperCase(), badge: badge, badgeColor: badgeColor),
            const SizedBox(height: 6),
            Text(subtitle, style: const TextStyle(color: NoryxTheme.muted, fontSize: 11, height: 1.35)),
            const SizedBox(height: 10),
            for (final entry in entries)
              _roleItemCard(entry, busy: busy, progress: progress),
          ],
        ),
      ),
    );
  }

  Widget _roleItemCard(
    ModelCatalogEntry entry, {
    required bool busy,
    required double? progress,
  }) {
    final isDownloaded = _installedIds.contains(entry.id);
    final isConnected = isDownloaded &&
        (entry.role == ModelRole.kws || _selectedRoleIds[entry.role] == entry.id);
    final isDownloading = _downloadingModelId == entry.id;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: NoryxTheme.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: isConnected
            ? Border.all(color: NoryxTheme.success.withValues(alpha: 0.45))
            : null,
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
                _miniChip('CONNECTED', NoryxTheme.success)
              else if (isDownloaded)
                _miniChip('DOWNLOADED', NoryxTheme.ink),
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
          if (isDownloading)
            _progressRow(progress)
          else if (isConnected)
            Wrap(
              spacing: 8,
              children: [
                _miniChip(
                  entry.role == ModelRole.kws
                      ? 'READY IN SECURITY CENTRE'
                      : 'SHA-256 VERIFIED · STORED',
                  NoryxTheme.success,
                ),
                TextButton.icon(
                  onPressed: busy || _workingPath != null ? null : () => _deleteRoleModel(entry),
                  icon: const Icon(Icons.delete_outline, size: 16, color: Colors.redAccent),
                  label: const Text('Delete', style: TextStyle(color: Colors.redAccent)),
                ),
              ],
            )
          else if (isDownloaded)
            Wrap(
              spacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: busy || _workingPath != null ? null : () => _connectExistingRoleModel(entry),
                  icon: const Icon(Icons.offline_bolt_outlined, size: 16),
                  label: const Text('Connect'),
                ),
                TextButton.icon(
                  onPressed: busy || _workingPath != null ? null : () => _deleteRoleModel(entry),
                  icon: const Icon(Icons.delete_outline, size: 16, color: Colors.redAccent),
                  label: const Text('Delete', style: TextStyle(color: Colors.redAccent)),
                ),
              ],
            )
          else
            FilledButton.tonalIcon(
              onPressed: busy || _workingPath != null ? null : () => _downloadRoleModel(entry),
              icon: const Icon(Icons.download_outlined, size: 16),
              label: const Text('Download & Connect'),
            ),
        ],
      ),
    );
  }

  Widget _progressRow(double? progress) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_downloadPhase.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(_downloadPhase, style: const TextStyle(fontSize: 10, color: NoryxTheme.cyan)),
            ),
          LinearProgressIndicator(value: progress),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  _downloadTotalBytes > 0
                      ? '${_size(_downloadReceivedBytes)} / ${_size(_downloadTotalBytes)} (${((progress ?? 0) * 100).toStringAsFixed(0)}%)'
                      : '${_size(_downloadReceivedBytes)} downloaded…',
                  style: const TextStyle(fontSize: 11, color: NoryxTheme.muted),
                ),
              ),
              TextButton(
                onPressed: () => setState(() => _cancelDownload = true),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ],
      );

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
                '• Zero automatic downloads: every file transfers only when you tap Download & Connect over HTTPS.\n'
                '• SHA-256 verified before commit: mismatched or HTML/error payloads are rejected atomically.\n'
                '• Text-only local LLM: no access to calls, SMS, email, contacts, apps, or settings.\n'
                '• Speaker matching is personalization only — never authentication or call authorization.\n'
                '• No silent Gemini cloud fallback and zero telemetry.',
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
