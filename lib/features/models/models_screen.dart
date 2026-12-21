import 'dart:io';

import 'package:flutter/material.dart';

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
  Future<Map<ModelRole, List<FileSystemEntity>>>? _files;
  LocalRuntimeConfig? _config;
  DeviceSnapshot? _device;
  final Map<String, GgufMetadata> _metadata = {};
  final Map<String, RuntimeBudgetAssessment> _assessments = {};
  final Map<String, Future<int>> _fileSizeFutures = {};
  String? _workingPath;
  String? _status;
  bool _savingConfig = false;
  String? _selectedModelPath;
  final _customUrlController = TextEditingController();
  String? _downloadingModelId;
  bool _cancelDownload = false;
  int _downloadReceivedBytes = 0;
  int _downloadTotalBytes = -1;

  @override
  void initState() {
    super.initState();
    _refresh();
    _loadConfiguration();
    _loadDeviceSnapshot();
    _loadSelectedModel();
  }

  @override
  void dispose() {
    _customUrlController.dispose();
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    setState(() => _files = _store.listFiles());
  }

  Future<void> _loadConfiguration() async {
    try {
      final value = await LocalRuntimePreferences.instance.read();
      if (mounted) setState(() => _config = value);
    } catch (error) {
      if (mounted) setState(() => _status = 'Could not read local runtime preferences: $error');
    }
  }


  Future<void> _loadSelectedModel() async {
    try {
      final value = await LocalRuntimePreferences.instance.readSelectedModelPath();
      if (value != null && !await File(value).exists()) {
        // A selected model can disappear after app data migration, manual
        // cleanup, or a failed import rollback. Do not display a stale model
        // as selectable and do not wait until inference to discover it.
        await LocalRuntimePreferences.instance.clearSelectedModelPath();
        if (mounted) {
          setState(() {
            _selectedModelPath = null;
            _status = 'The previously selected model file is missing. Its selection was cleared; import the model again.';
          });
        }
        return;
      }
      if (mounted) setState(() => _selectedModelPath = value);
    } catch (error) {
      if (mounted) setState(() => _status = 'Could not restore the selected local model: $error');
    }
  }

  Future<void> _clearSelectedModel() async {
    setState(() => _workingPath = _selectedModelPath ?? _llm.activePath ?? 'selection');
    try {
      await _llm.unload();
      await LocalRuntimePreferences.instance.clearSelectedModelPath();
      if (mounted) setState(() {
        _selectedModelPath = null;
        _status = 'Selected local model cleared. NORYX will not auto-load an LLM for text reasoning.';
      });
    } catch (error) {
      if (mounted) setState(() => _status = 'Could not clear selected model: $error');
    } finally {
      if (mounted) setState(() => _workingPath = null);
    }
  }

  Future<void> _loadDeviceSnapshot() async {
    try {
      final value = await AndroidBridge().getDeviceInfo();
      if (mounted) setState(() => _device = value);
    } catch (error) {
      if (mounted) setState(() => _status = 'Device resource information unavailable: $error');
    }
  }

  Future<void> _saveConfig(LocalRuntimeConfig value) async {
    setState(() => _savingConfig = true);
    try {
      final validated = value.validated();
      await LocalRuntimePreferences.instance.save(validated);
      if (mounted) setState(() {
        _config = validated;
        _status = 'Local runtime preferences saved on this device.';
      });
    } catch (error) {
      if (mounted) setState(() => _status = 'Preference save failed: $error');
    } finally {
      if (mounted) setState(() => _savingConfig = false);
    }
  }

  Future<void> _import(ModelRole role) async {
    setState(() => _status = 'Importing ${role.label.toLowerCase()} files…');
    try {
      final imported = await _store.importFiles(role);
      if (!mounted) return;
      setState(() => _status = imported.isEmpty
          ? 'No files selected.'
          : role == ModelRole.kws
              ? 'Imported and structurally validated one KWS pack (${imported.length} files). SHA-256 is verified. ONNX runtime compatibility and detection accuracy remain unverified.'
              : 'Imported ${imported.length} file(s). Integrity recorded; runtime compatibility and licensing still require review.');
      _refresh();
    } catch (error) {
      if (mounted) setState(() => _status = 'Import failed: $error');
    }
  }

  Future<void> _inspect(File file) async {
    final path = file.path;
    setState(() {
      _workingPath = path;
      _status = 'Reading GGUF metadata without loading tensor weights…';
    });
    try {
      if (!await _store.verifyImportedFile(ModelRole.llm, file)) {
        throw StateError('Model integrity check failed. Re-import this file before inspecting it.');
      }
      final metadata = await GgufInspector.inspect(file);
      // Header inspection is a file-local operation and must remain useful
      // offline. Telemetry is a separate optional step; inference will still
      // fail closed unless it can retrieve fresh memory/thermal data.
      DeviceSnapshot? device;
      RuntimeBudgetAssessment? assessment;
      String status = 'GGUF header inspected. Model identity, architecture and declared licence are self-reported and unverified.';
      try {
        device = await AndroidBridge().getDeviceInfo();
        final config = _config ?? await LocalRuntimePreferences.instance.read();
        assessment = LocalRuntimePolicy.assess(
          device: device,
          metadata: metadata,
          contextSize: config.contextSize,
        );
        status = assessment.accepted
            ? 'GGUF metadata inspected. Current memory admission passed, but native compatibility and runtime allocation are not verified.'
            : 'GGUF metadata inspected. Current memory admission is blocked: ${assessment.reason}';
      } catch (telemetryError) {
        status = 'GGUF metadata inspected offline. Android memory/thermal telemetry is unavailable (${telemetryError.runtimeType}); inference will fail closed until live telemetry is available.';
      }
      if (!mounted) return;
      setState(() {
        _device = device;
        _metadata[path] = metadata;
        if (assessment != null) {
          _assessments[path] = assessment;
        } else {
          _assessments.remove(path);
        }
        _status = status;
      });
    } catch (error) {
      if (mounted) setState(() => _status = 'Model inspection failed: $error');
    } finally {
      if (mounted) setState(() => _workingPath = null);
    }
  }

  Future<void> _selectForReasoning(File file) async {
    setState(() {
      _workingPath = file.path;
      _status = 'Verifying the imported model and reading its bounded GGUF header…';
    });
    try {
      if (!await _store.verifyImportedFile(ModelRole.llm, file)) {
        throw StateError('Model integrity check failed. Re-import this file before selecting it.');
      }
      final metadata = await GgufInspector.inspect(file);
      final config = _config ?? await LocalRuntimePreferences.instance.read();
      if (metadata.tensorCount <= 0) {
        throw StateError('This GGUF contains no tensors. Vocabulary-only and metadata-only files cannot be selected as a language model.');
      }
      if (metadata.contextLength == null || metadata.contextLength! < config.contextSize) {
        throw StateError('The model metadata does not declare the configured ${config.contextSize}-token context window. Reduce the context setting or choose another model.');
      }
      if (metadata.estimateKvCacheBytes(config.contextSize) == null) {
        throw StateError('The GGUF attention metadata is insufficient for the current KV-cache safety estimate. This model cannot be selected by the current runtime policy.');
      }

      // Model selection is metadata-only. Loading here would keep a large native
      // model resident while the user is not asking it to reason. ChatScreen
      // performs memory admission and loads the model only for a real request.
      if (_llm.isLoaded && _llm.activePath != file.path) await _llm.unload();
      await LocalRuntimePreferences.instance.selectModelPath(file.path);
      if (!mounted) return;
      setState(() {
        _selectedModelPath = file.path;
        _metadata[file.path] = metadata;
        _status = 'Selected for on-demand local reasoning. No model weights were loaded. RAM and thermal admission will be checked again immediately before inference.';
      });
    } catch (error) {
      if (mounted) setState(() => _status = 'Model selection refused: $error');
    } finally {
      if (mounted) setState(() => _workingPath = null);
    }
  }

  Future<void> _unload() async {
    setState(() {
      _workingPath = _llm.activePath ?? 'runtime';
      _status = 'Stopping inference and releasing native model resources…';
    });
    try {
      await _llm.unload();
      if (mounted) setState(() => _status = 'Local model unloaded.');
    } catch (error) {
      if (mounted) setState(() => _status = 'Model unload reported an error: $error');
    } finally {
      if (mounted) setState(() => _workingPath = null);
    }
  }

  Future<void> _downloadModel({
    required String id,
    required String label,
    required String url,
    required String fileName,
  }) async {
    if (_downloadingModelId != null || _workingPath != null) return;
    setState(() {
      _downloadingModelId = id;
      _cancelDownload = false;
      _downloadReceivedBytes = 0;
      _downloadTotalBytes = -1;
      _status = 'Downloading $label over HTTPS…';
    });
    try {
      final record = await _store.downloadGgufFromUrl(
        url: url,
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
      final config = _config ?? await LocalRuntimePreferences.instance.read();
      var autoConnected = false;
      if (metadata.tensorCount > 0 &&
          metadata.contextLength != null &&
          metadata.contextLength! >= config.contextSize &&
          metadata.estimateKvCacheBytes(config.contextSize) != null) {
        if (_llm.isLoaded && _llm.activePath != file.path) await _llm.unload();
        await LocalRuntimePreferences.instance.selectModelPath(file.path);
        autoConnected = true;
      }
      if (!mounted) return;
      setState(() {
        _metadata[file.path] = metadata;
        if (autoConnected) {
          _selectedModelPath = file.path;
          _status =
              'Downloaded, SHA-256 verified, and connected "$label" for on-demand local reasoning. Open Assistant to use it.';
        } else {
          _status =
              'Downloaded and SHA-256 verified "$label". Tap "Inspect" or lower context size in Runtime settings to select it.';
        }
      });
      _refresh();
    } catch (error) {
      if (mounted) setState(() => _status = 'Model download failed: $error');
    } finally {
      if (mounted) {
        setState(() {
          _downloadingModelId = null;
          _cancelDownload = false;
        });
      }
    }
  }

  String _size(int bytes) => LocalRuntimePolicy.formatBytes(bytes);

  Future<int> _fileSize(File file) =>
      _fileSizeFutures.putIfAbsent(file.path, file.length);

  @override
  Widget build(BuildContext context) {
    final config = _config;
    return ValueListenableBuilder<String?>(
      valueListenable: _llm.activePathListenable,
      builder: (context, activePath, _) => Scaffold(
      appBar: AppBar(
        title: const Text('Model manager'),
        actions: [
          IconButton(tooltip: 'Refresh inventory', onPressed: _refresh, icon: const Icon(Icons.refresh)),
          if (_llm.isLoaded) IconButton(tooltip: 'Unload model but keep it selected', onPressed: _unload, icon: const Icon(Icons.eject)),
        ],
      ),
      body: _files == null || config == null
          ? const Center(child: CircularProgressIndicator())
          : FutureBuilder<Map<ModelRole, List<FileSystemEntity>>>(
              future: _files,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return Center(child: Text('Model inventory failed: ${snapshot.error}'));
                }
                final files = snapshot.data ?? const {};
                return ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    _runtimeCard(config),
                    const SizedBox(height: 12),
                    _resourceCard(),
                    const SizedBox(height: 12),
                    _downloadCatalogCard(),
                    const SizedBox(height: 12),
                    _safetyBoundariesCard(),
                    if (_selectedModelPath != null) ...[
                      const SizedBox(height: 10),
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Row(children: [
                            const Icon(Icons.offline_bolt_outlined, color: NoryxTheme.cyan),
                            const SizedBox(width: 10),
                            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              const Text('ON-DEMAND LOCAL MODEL', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 11)),
                              Text(_selectedModelPath!.split(Platform.pathSeparator).last, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: NoryxTheme.muted, fontSize: 11)),
                              const Text('No weights remain loaded while idle. RAM/thermal checks run before each inference.', style: TextStyle(color: NoryxTheme.muted, fontSize: 10)),
                            ])),
                            TextButton(onPressed: _workingPath == null ? _clearSelectedModel : null, child: const Text('Clear')),
                          ]),
                        ),
                      ),
                    ],
                    if (_status != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: NoryxTheme.surfaceAlt, borderRadius: BorderRadius.circular(12)),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          const Icon(Icons.info_outline, color: NoryxTheme.cyan, size: 18),
                          const SizedBox(width: 10),
                          Expanded(child: Text(_status!, style: const TextStyle(height: 1.4))),
                        ]),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(color: NoryxTheme.surfaceAlt, borderRadius: BorderRadius.circular(14)),
                      child: const Text(
                        'Model files are never downloaded by NORYX. Import weights you obtained yourself. GGUF inspection reads only a bounded metadata header. Displayed model identity, version and license are self-declared metadata, not verified provenance or legal permission. A valid header and SHA-256 match do not prove model quality, license rights, tokenizer suitability or successful runtime compatibility.',
                        style: TextStyle(height: 1.4, color: NoryxTheme.muted),
                      ),
                    ),
                    const SizedBox(height: 14),
                    ...ModelRole.values.map((role) {
                      final roleFiles = files[role] ?? const [];
                      final ggufFiles = roleFiles.whereType<File>().where((file) => file.path.toLowerCase().endsWith('.gguf')).toList();
                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Column(children: [
                            ListTile(
                              leading: Icon(role == ModelRole.llm ? Icons.psychology_outlined : Icons.model_training_outlined, color: NoryxTheme.cyan),
                              title: Text(role.label),
                              subtitle: Text(
                                roleFiles.isEmpty
                                    ? role == ModelRole.kws
                                        ? 'Not imported · select one 5-file Zipformer2 pack'
                                        : 'Not imported'
                                    : role == ModelRole.kws
                                        ? 'Active pack: ${roleFiles.length} files · structure checked, native runtime unverified'
                                        : '${roleFiles.length} file(s) imported · compatibility unverified',
                              ),
                              trailing: IconButton(tooltip: role == ModelRole.kws ? 'Replace active KWS pack' : 'Import model files', onPressed: _workingPath == null ? () => _import(role) : null, icon: const Icon(Icons.file_upload_outlined)),
                            ),
                            if (role == ModelRole.kws)
                              const Padding(
                                padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    'Select exactly five files together: encoder*.onnx, decoder*.onnx, joiner*.onnx, tokens.txt and model-tokenized keywords.txt. Import replaces the active pack only after file/hash/keyword validation. Do not select a ZIP, test audio, README or extra models.',
                                    style: TextStyle(fontSize: 11, height: 1.4, color: NoryxTheme.muted),
                                  ),
                                ),
                              ),
                            if (role == ModelRole.llm && ggufFiles.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                                child: Column(children: [
                                ...ggufFiles.map((file) => _modelFileCard(file, activePath)),
                              ]),
                              ),
                          ]),
                        ),
                      );
                    }),
                  ],
                );
              },
            ),
      ),
    );
  }

  Widget _runtimeCard(LocalRuntimeConfig config) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Row(children: [Icon(Icons.tune, color: NoryxTheme.cyan), SizedBox(width: 9), Text('LOCAL INFERENCE POLICY', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 1.1))]),
            const SizedBox(height: 8),
            const Text('Conservative defaults. Preferences apply to the next model load.', style: TextStyle(color: NoryxTheme.muted, fontSize: 12)),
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
              label: 'Inference backend',
              value: config.gpuMode,
              values: const [GpuMode.cpuOnly],
              labelFor: (value) => 'CPU only (Vulkan pending verification)',
              onChanged: (value) => _saveConfig(config.copyWith(gpuMode: value)),
            ),
            if (_savingConfig) const LinearProgressIndicator(minHeight: 2),
            const SizedBox(height: 8),
            Text('Vulkan offload is intentionally disabled for this milestone. Pub.dev\'s 0.2.6 changelog states that GGML_VULKAN is compiled into its native library and adds GPU detection. That is publisher documentation, not an independent audit of the resolved archive/.so or proof that this handset has a stable or faster Vulkan path. The publisher is marked unverified. Inspect the exact resolved archive, ABI-specific native libraries and symbols, then benchmark this handset for correctness, RAM, throughput, thermal behavior and battery before enabling GPU layers. Current GGUF metadata and memory estimates are advisory, not a benchmark or compatibility guarantee.', style: TextStyle(color: NoryxTheme.muted, fontSize: 11, height: 1.35)),
          ]),
        ),
      );

  Widget _settingDropdown<T>({
    required String label,
    required T value,
    required List<T> values,
    required String Function(T) labelFor,
    required ValueChanged<T> onChanged,
  }) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(children: [
          Expanded(child: Text(label, style: const TextStyle(fontSize: 13))),
          const SizedBox(width: 12),
          DropdownButton<T>(
            value: value,
            items: values.map((item) => DropdownMenuItem<T>(value: item, child: Text(labelFor(item), style: const TextStyle(fontSize: 12)))).toList(),
            onChanged: _savingConfig || _workingPath != null ? null : (item) { if (item != null) onChanged(item); },
          ),
        ]),
      );

  Widget _downloadCatalogCard() {
    final device = _device;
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
            const Text(
              'RECOMMENDED LOCAL MODELS (IN-APP DOWNLOAD)',
              style: TextStyle(color: NoryxTheme.cyan, fontSize: 10, letterSpacing: 1.2, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 6),
            const Text(
              'Downloads run only when you tap Download (HTTPS only, never automatic). Each file is GGUF-validated, SHA-256 verified, and auto-connected for local Assistant reasoning.',
              style: TextStyle(color: NoryxTheme.muted, fontSize: 11, height: 1.35),
            ),
            const SizedBox(height: 10),
            for (final item in kRecommendedGgufModels)
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: NoryxTheme.surfaceAlt, borderRadius: BorderRadius.circular(12)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(item.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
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
                    Text(item.summary, style: const TextStyle(color: Colors.white70, fontSize: 11, height: 1.3)),
                    const SizedBox(height: 8),
                    if (_downloadingModelId == item.id) ...[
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
                    ] else
                      FilledButton.tonalIcon(
                        onPressed: busy || _workingPath != null
                            ? null
                            : () => _downloadModel(
                                  id: item.id,
                                  label: item.name,
                                  url: item.downloadUrl,
                                  fileName: item.fileName,
                                ),
                        icon: const Icon(Icons.download_outlined, size: 16),
                        label: const Text('Download & Connect'),
                      ),
                  ],
                ),
              ),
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
            if (_downloadingModelId == 'custom') ...[
              LinearProgressIndicator(value: progress),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _downloadTotalBytes > 0
                          ? '${_size(_downloadReceivedBytes)} / ${_size(_downloadTotalBytes)}'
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
            ] else
              OutlinedButton.icon(
                onPressed: busy || _workingPath != null
                    ? null
                    : () {
                        final rawUrl = _customUrlController.text.trim();
                        final parsed = Uri.tryParse(rawUrl);
                        if (parsed == null || parsed.scheme != 'https' || parsed.pathSegments.isEmpty) {
                          setState(() => _status = 'Enter a valid https:// link ending in .gguf.');
                          return;
                        }
                        final name = parsed.pathSegments.last.isNotEmpty
                            ? parsed.pathSegments.last
                            : 'custom-model.gguf';
                        _downloadModel(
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

  Widget _safetyBoundariesCard() => const Card(
        child: Padding(
          padding: EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'LOCAL MODEL SAFETY RESTRICTIONS',
                style: TextStyle(color: NoryxTheme.cyan, fontSize: 10, letterSpacing: 1.2, fontWeight: FontWeight.w800),
              ),
              SizedBox(height: 6),
              Text(
                '• Text generation only: the local LLM cannot place calls, send SMS/emails, open apps, read contacts, or change settings.\n'
                '• Hardware-guarded: RAM reserve and thermal checks block loading if Android is low on memory or overheating.\n'
                '• Strict privacy: no silent Gemini cloud fallback, no background auto-downloads, and zero telemetry.\n'
                '• GPU note: Vulkan GPU offload stays disabled (CPU-only verified) until benchmarked on your device.',
                style: TextStyle(color: Colors.white70, fontSize: 11, height: 1.45),
              ),
            ],
          ),
        ),
      );

  Widget _resourceCard() {
    final device = _device;
    if (device == null) {
      return const Card(child: Padding(padding: EdgeInsets.all(14), child: Text('System memory and thermal information unavailable. Model loading will fail closed if Android cannot provide these readings.', style: TextStyle(color: NoryxTheme.muted, height: 1.4))));
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('CURRENT DEVICE BUDGET', style: TextStyle(color: NoryxTheme.cyan, fontSize: 10, letterSpacing: 1.2, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          _ReportLine('Device', '${device.manufacturer} ${device.model}'),
          _ReportLine('SoC', device.socModel),
          _ReportLine('Device ABIs', device.supportedAbis.join(', ')),
          _ReportLine('NORYX app process', device.is64BitProcess ? '64-bit process' : '32-bit or unverified'),
          _ReportLine('CPU threads available to app', device.cpuCores.toString()),
          _ReportLine('System RAM (kernel accessible)', _size(device.totalRamBytes)),
          _ReportLine('Available system RAM', _size(device.availableRamBytes)),
          _ReportLine('Android low-memory threshold', _size(device.memoryThresholdBytes)),
          _ReportLine('Available internal storage', _size(device.freeStorageBytes)),
          _ReportLine('Battery', device.batteryPercent < 0 ? 'Unavailable' : '${device.batteryPercent}%'),
          _ReportLine('Android low-memory flag', device.lowMemory ? 'ACTIVE' : 'Not active'),
          _ReportLine('Thermal state', device.thermalStatus ?? 'Not exposed'),
          _ReportLine('OpenGL ES', device.glEsVersion ?? 'Not reported'),
          _ReportLine(
            'GPU Vulkan support',
            device.vulkanHardwareLevel != null
                ? 'Level ${device.vulkanHardwareLevel}${device.vulkanCompute ? " + compute" : ""} (libggml-vulkan not bundled; CPU-only)'
                : 'Not reported (CPU-only)',
          ),
        ]),
      ),
    );
  }

  String _displayAuthorAndOrganization(GgufMetadata metadata) {
    final values = [metadata.author, metadata.organization]
        .whereType<String>()
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty);
    final display = values.join(' · ');
    return display.isEmpty ? 'Not declared' : display;
  }

  Widget _modelFileCard(File file, String? activePath) {
    final selected = _selectedModelPath == file.path;
    final metadata = _metadata[file.path];
    final assessment = _assessments[file.path];
    final busy = _workingPath == file.path;
    final active = activePath == file.path;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: NoryxTheme.surfaceAlt, borderRadius: BorderRadius.circular(13)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(file.uri.pathSegments.last, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        if (selected)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('SELECTED FOR ON-DEMAND LOCAL REASONING', style: TextStyle(color: NoryxTheme.cyan, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: .8)),
          ),
        if (active)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('CURRENTLY ACTIVE IN MEMORY', style: TextStyle(color: Colors.orangeAccent, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: .8)),
          ),
        FutureBuilder<int>(
          future: _fileSize(file),
          builder: (context, snapshot) => Text(
            snapshot.hasData ? _size(snapshot.data!) : 'File size ${snapshot.hasError ? 'unavailable' : 'reading…'}',
            style: const TextStyle(color: NoryxTheme.muted, fontSize: 11),
          ),
        ),
        if (metadata != null) ...[
          const SizedBox(height: 8),
          _ReportLine('Model', metadata.name?.trim().isNotEmpty == true ? metadata.name!.trim() : 'Not declared'),
          _ReportLine('Architecture', metadata.architecture ?? 'Unknown'),
          _ReportLine('GGUF container', 'v${metadata.version} · ${metadata.tensorCount} tensors'),
          _ReportLine('Model version', metadata.modelVersion ?? 'Not declared'),
          _ReportLine('Author / org', _displayAuthorAndOrganization(metadata)),
          _ReportLine('Dominant tensor type', metadata.quantizationLabel),
          _ReportLine('Declared license (unverified)', metadata.declaredLicense ?? metadata.licenseName ?? 'Not declared'),
          if (metadata.licenseLink != null) _ReportLine('License link (unverified)', metadata.licenseLink!),
          if (metadata.repositoryUrl != null) _ReportLine('Repository (unverified)', metadata.repositoryUrl!),
          _ReportLine('Layers', metadata.blockCount?.toString() ?? 'Unknown'),
          _ReportLine('Embedding', metadata.embeddingLength?.toString() ?? 'Unknown'),
          _ReportLine('Training context', metadata.contextLength?.toString() ?? 'Not declared'),
          if (metadata.homepageUrl != null) _ReportLine('Homepage (unverified)', metadata.homepageUrl!),
        ],
        if (assessment != null) ...[
          const SizedBox(height: 6),
          Text(assessment.accepted ? 'Current memory admission: PASS' : 'Current memory admission: BLOCKED', style: TextStyle(color: assessment.accepted ? Colors.greenAccent : Colors.orangeAccent, fontSize: 11, fontWeight: FontWeight.w700)),
          Text(assessment.reason, style: const TextStyle(color: NoryxTheme.muted, fontSize: 11, height: 1.35)),
          for (final warning in assessment.warnings)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('• $warning', style: const TextStyle(color: NoryxTheme.muted, fontSize: 10, height: 1.3)),
            ),
          _ReportLine('Estimated peak native memory', _size(assessment.estimatedPeakBytes)),
          _ReportLine('Reserved for Android/system', _size(assessment.requiredSystemReserveBytes)),
          _ReportLine('Available after reserve', _size(assessment.availableAfterReserveBytes)),
        ],
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          OutlinedButton.icon(
            onPressed: busy ? null : () => _inspect(file),
            icon: const Icon(Icons.fact_check_outlined, size: 16),
            label: const Text('Inspect'),
          ),
          FilledButton.tonalIcon(
            onPressed: busy ? null : selected ? null : () => _selectForReasoning(file),
            icon: busy ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)) : Icon(selected ? Icons.check_circle : Icons.radio_button_checked, size: 16),
            label: Text(selected ? 'Selected' : 'Use for reasoning'),
          ),
        ]),
      ]),
    );
  }
}

class _ReportLine extends StatelessWidget {
  const _ReportLine(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 130, child: Text(label, style: const TextStyle(color: NoryxTheme.muted, fontSize: 11))),
          Expanded(child: Text(value, textAlign: TextAlign.end, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
        ]),
      );
}
