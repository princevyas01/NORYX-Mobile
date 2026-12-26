import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/models/noryx_state.dart';
import '../../core/services/model_store.dart';
import '../../core/theme/noryx_theme.dart';
import '../models/models_screen.dart';

class NoryxModelDescriptor {
  const NoryxModelDescriptor({
    required this.modelId,
    required this.revision,
    required this.role,
    required this.sha256,
    required this.licenseId,
    required this.sourceUrl,
    required this.attribution,
    required this.supportedAbis,
    required this.estimatedResidentBytes,
    required this.estimatedPeakAdditionalBytes,
  });

  final String modelId;
  final String revision;
  final String role;
  final String sha256;
  final String licenseId;
  final String sourceUrl;
  final String attribution;
  final List<String> supportedAbis;
  final int estimatedResidentBytes;
  final int estimatedPeakAdditionalBytes;

  Map<String, Object?> toMap() => {
        'modelId': modelId,
        'revision': revision,
        'role': role,
        'sha256': sha256,
        'licenseId': licenseId,
        'sourceUrl': sourceUrl,
        'attribution': attribution,
        'supportedAbis': supportedAbis,
        'estimatedResidentBytes': estimatedResidentBytes,
        'estimatedPeakAdditionalBytes': estimatedPeakAdditionalBytes,
        'licenseReviewed': true,
      };
}

/// Offline-only local model registry UI component.
///
/// Zero remote downloads are offered here. Users can inspect APK-bundled
/// offline models, import custom local `.gguf` / `.onnx` files, or open the
/// main Model Manager.
class NoryxModelManagerScreen extends StatefulWidget {
  const NoryxModelManagerScreen({
    super.key,
    required this.catalog,
  });

  final List<NoryxModelDescriptor> catalog;

  @override
  State<NoryxModelManagerScreen> createState() =>
      _NoryxModelManagerScreenState();
}

class _NoryxModelManagerScreenState extends State<NoryxModelManagerScreen> {
  static const _channel = MethodChannel('com.noryx.mobile/models');
  final _store = ModelStore();

  List<Map<String, dynamic>> _models = const [];
  bool _loading = false;
  bool _importing = false;
  String? _error;
  String? _status;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final raw = await _channel.invokeListMethod<dynamic>('listModels');
      if (!mounted) return;
      setState(() {
        _models = (raw ?? const [])
            .whereType<Map>()
            .map((entry) => Map<String, dynamic>.from(entry))
            .toList(growable: false);
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message ?? error.code);
    } on MissingPluginException {
      // Host build does not expose a separate native registry channel; bundled
      // models are managed through ModelStore / Model Manager.
      if (!mounted) return;
      setState(() => _models = const []);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _importLocalGguf() async {
    setState(() {
      _importing = true;
      _error = null;
      _status = null;
    });
    try {
      final records = await _store.importFiles(ModelRole.llm);
      if (!mounted) return;
      if (records.isEmpty) {
        setState(() => _status = 'Import cancelled.');
      } else {
        setState(() => _status =
            'Imported ${records.map((r) => r.name).join(', ')} into private offline storage.');
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Local import failed: $error');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _import(NoryxModelDescriptor descriptor) async {
    final acknowledged = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Review model license'),
        content: Text(
          'Model: ${descriptor.modelId}\n'
          'Revision: ${descriptor.revision}\n'
          'License: ${descriptor.licenseId}\n'
          'SHA-256: ${descriptor.sha256}\n\n'
          'Source: ${descriptor.sourceUrl}\n\n'
          'The selected local file will be copied into NORYX private storage. '
          'No remote download occurs.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('I reviewed this license'),
          ),
        ],
      ),
    );
    if (acknowledged != true) return;

    try {
      await _channel.invokeMapMethod<String, dynamic>(
        'importModel',
        descriptor.toMap(),
      );
      await _refresh();
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message ?? error.code);
    }
  }

  Future<void> _remove(String modelId) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove local model?'),
        content: Text(
          '$modelId will be removed after NORYX confirms that no inference '
          'lease is active.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await _channel.invokeMethod<bool>('removeModel', {'modelId': modelId});
      await _refresh();
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message ?? error.code);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Local model registry'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text('Bundled & local models', style: theme.textTheme.headlineSmall),
            const SizedBox(height: 6),
            Text(
              'NORYX runs 100% offline. Core speech, wake-word, voice, and '
              '27-intent language models are bundled inside this APK, and you '
              'can import your own local .gguf or .onnx files anytime.',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 14),
            ValueListenableBuilder<BundledModelSetupState>(
              valueListenable: BundledModelBootstrapper.state,
              builder: (_, setup, _) => Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            setup.installed
                                ? Icons.verified_outlined
                                : setup.error != null
                                    ? Icons.error_outline
                                    : Icons.inventory_2_outlined,
                            color: setup.installed
                                ? NoryxTheme.success
                                : setup.error != null
                                    ? NoryxTheme.danger
                                    : NoryxTheme.cyan,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              setup.installing
                                  ? 'Installing bundled offline models…'
                                  : setup.installed
                                      ? 'Bundled offline models ready (${setup.modelCount > 0 ? setup.modelCount : 7} included)'
                                      : setup.error != null
                                          ? 'Bundled setup needs attention'
                                          : 'Bundled offline models',
                              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                            ),
                          ),
                        ],
                      ),
                      if (setup.installing) ...[
                        const SizedBox(height: 8),
                        LinearProgressIndicator(value: setup.progressFraction, minHeight: 3),
                        if (setup.currentModel.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(setup.currentModel, style: const TextStyle(fontSize: 11, color: NoryxTheme.muted)),
                        ],
                      ] else if (setup.error != null) ...[
                        const SizedBox(height: 6),
                        Text(setup.error!, style: const TextStyle(fontSize: 11, color: NoryxTheme.danger)),
                      ],
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            onPressed: () => Navigator.of(context).pushReplacement(
                              MaterialPageRoute(builder: (_) => const ModelsScreen()),
                            ),
                            icon: const Icon(Icons.tune, size: 16),
                            label: const Text('Open Model Manager'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _importing ? null : _importLocalGguf,
                            icon: const Icon(Icons.folder_open_outlined, size: 16),
                            label: Text(_importing ? 'Importing…' : 'Import Local GGUF'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (_loading) const LinearProgressIndicator(),
            if (_status != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: NoryxTheme.surfaceAlt,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: NoryxTheme.hairline),
                ),
                child: Text(_status!, style: theme.textTheme.bodyMedium),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 10),
              Material(
                color: theme.colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(_error!, style: theme.textTheme.bodyMedium),
                ),
              ),
            ],
            if (_models.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text('Native registry entries', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              ..._models.map((model) {
                final size = (model['fileBytes'] as num?)?.toInt() ?? 0;
                return Card(
                  child: ListTile(
                    title: Text('${model['modelId']}'),
                    subtitle: Text(
                      '${model['role']} • ${model['licenseId']}\n'
                      'SHA-256: ${model['sha256']}\n'
                      'File size: ${_formatBytes(size)}',
                    ),
                    isThreeLine: true,
                    trailing: IconButton(
                      tooltip: 'Remove model',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _remove('${model['modelId']}'),
                    ),
                  ),
                );
              }),
            ],
            if (widget.catalog.isNotEmpty) ...[
              const SizedBox(height: 20),
              Text('Reviewed local imports', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              ...widget.catalog.map(
                (descriptor) => Card(
                  child: ListTile(
                    title: Text(descriptor.modelId),
                    subtitle: Text(
                      '${descriptor.role} • ${descriptor.licenseId}\n'
                      'Revision ${descriptor.revision}',
                    ),
                    trailing: FilledButton.tonal(
                      onPressed: _loading ? null : () => _import(descriptor),
                      child: const Text('Import'),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
