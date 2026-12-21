import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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

/// Registry UI component. The host app must supply a reviewed model catalog;
/// this widget does not invent model URLs, licenses, hashes, or memory figures.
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

  List<Map<String, dynamic>> _models = const [];
  bool _loading = false;
  String? _error;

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
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _import(NoryxModelDescriptor descriptor) async {
    final acknowledged = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Review model license'),
        content: Text(
          'Model: ${descriptor.modelId}\\n'
          'Revision: ${descriptor.revision}\\n'
          'License: ${descriptor.licenseId}\\n'
          'SHA-256: ${descriptor.sha256}\\n\\n'
          'Source: ${descriptor.sourceUrl}\\n\\n'
          'The selected file will be copied into NORYX private storage. '
          'No model is downloaded automatically.',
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
        title: const Text('Native model registry'),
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
          Text('Local models', style: theme.textTheme.headlineSmall),
          const SizedBox(height: 6),
          Text(
            'Models are imported from files you select. NORYX verifies the '
            'declared SHA-256 before placing a copy in private storage.',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 16),
          if (_loading) const LinearProgressIndicator(),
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
          if (_models.isEmpty && !_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Text('No local models have been imported.'),
            ),
          ..._models.map((model) {
            final size = (model['fileBytes'] as num?)?.toInt() ?? 0;
            return Card(
              child: ListTile(
                title: Text('${model['modelId']}'),
                subtitle: Text(
                  '${model['role']} • ${model['licenseId']}\\n'
                  'SHA-256: ${model['sha256']}\\n'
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
          const SizedBox(height: 20),
          Text('Available reviewed models', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          if (widget.catalog.isEmpty) ...[
            const Text(
              'No separate native catalog entries are registered here. '
              'Use the built-in Model Manager to download recommended local '
              'GGUF models over HTTPS, inspect hardware compatibility, or '
              'import local model files.',
            ),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: () => Navigator.of(context).pushReplacement(
                MaterialPageRoute(builder: (_) => const ModelsScreen()),
              ),
              icon: const Icon(Icons.download_outlined),
              label: const Text('Open Model Manager & Downloader'),
            ),
          ],
          ...widget.catalog.map(
            (descriptor) => Card(
              child: ListTile(
                title: Text(descriptor.modelId),
                subtitle: Text(
                  '${descriptor.role} • ${descriptor.licenseId}\\n'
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
