import 'package:flutter/material.dart';
import '../../core/bridges/noryx_gemini_bridge.dart';

class NoryxGeminiSettingsScreen extends StatefulWidget {
  const NoryxGeminiSettingsScreen({super.key});

  @override
  State<NoryxGeminiSettingsScreen> createState() =>
      _NoryxGeminiSettingsScreenState();
}

class _NoryxGeminiSettingsScreenState
    extends State<NoryxGeminiSettingsScreen> {
  final _bridge = NoryxGeminiBridge();
  final _keyController = TextEditingController();
  bool _loading = true;
  bool _cloudEnabled = false;
  bool _keyConfigured = false;
  String? _error;
  String? _message;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _keyController.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final settings = await _bridge.settings();
      if (!mounted) return;
      setState(() {
        _cloudEnabled = settings['cloudEnabled'] == true;
        _keyConfigured = settings['apiKeyConfigured'] == true;
      });
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _setCloud(bool value) async {
    setState(() {
      _loading = true;
      _error = null;
      _message = null;
    });
    try {
      await _bridge.setCloudEnabled(value);
      if (!mounted) return;
      setState(() {
        _cloudEnabled = value;
        _message = value
            ? 'Cloud requests are enabled. Every task still requires separate approval.'
            : 'Cloud requests are disabled. Pending consent requests were cleared.';
      });
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _saveKey() async {
    final value = _keyController.text.trim();
    if (value.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
      _message = null;
    });
    try {
      await _bridge.saveApiKey(value);
      _keyController.clear();
      if (!mounted) return;
      setState(() {
        _keyConfigured = true;
        _message = 'API key encrypted and stored in Android Keystore-backed storage.';
      });
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _deleteKey() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Gemini API key?'),
        content: const Text(
          'NORYX will delete the locally stored encrypted API key. '
          'This does not revoke the key at Google.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete key'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await _bridge.deleteApiKey();
      if (!mounted) return;
      setState(() {
        _keyConfigured = false;
        _message = 'Local API key deleted. Revoke it separately in your Google account if needed.';
      });
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Gemini native vault')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
        Text('Gemini connection', style: theme.textTheme.headlineSmall),
        const SizedBox(height: 8),
        const Text(
          'Cloud processing is optional and disabled by default. '
          'Enabling it does not authorize a task. NORYX must display a '
          'task-specific disclosure and obtain a separate confirmation '
          'before sending that exact payload to Google.',
        ),
        const SizedBox(height: 16),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Allow Gemini requests'),
          subtitle: Text(_cloudEnabled ? 'Enabled, per-task approval remains required' : 'Disabled'),
          value: _cloudEnabled,
          onChanged: _loading ? null : _setCloud,
        ),
        const Divider(height: 28),
        Text('API key', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        TextField(
          controller: _keyController,
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            labelText: 'Gemini API key',
            hintText: 'Paste your user-provided key',
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: FilledButton(
                onPressed: _loading ? null : _saveKey,
                child: const Text('Save encrypted key'),
              ),
            ),
            const SizedBox(width: 8),
            if (_keyConfigured)
              OutlinedButton(
                onPressed: _loading ? null : _deleteKey,
                child: const Text('Delete'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          _keyConfigured
              ? 'A key is stored locally. Its value is never displayed here.'
              : 'No API key is stored.',
          style: theme.textTheme.bodySmall,
        ),
        if (_loading) ...[
          const SizedBox(height: 16),
          const LinearProgressIndicator(),
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
        ],
        if (_message != null) ...[
          const SizedBox(height: 12),
          Text(_message!, style: TextStyle(color: theme.colorScheme.primary)),
        ],
        ],
      ),
    );
  }
}

/// Shows a per-task disclosure. A caller must pass the exact prompt returned by
/// the native consent gate; no blanket or reusable cloud-consent token exists.
Future<bool> showNoryxGeminiConsentDialog(
  BuildContext context,
  NoryxCloudConsentPrompt prompt,
) async {
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Send this task to Gemini?'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _DisclosureRow(label: 'Task', value: prompt.taskType),
                  _DisclosureRow(label: 'Model', value: prompt.modelId),
                  _DisclosureRow(label: 'Why cloud is needed', value: prompt.reason),
                  _DisclosureRow(label: 'Data being sent', value: prompt.contentDisclosure),
                  _DisclosureRow(
                    label: 'Data categories',
                    value: prompt.dataCategories.join(', '),
                  ),
                  _DisclosureRow(
                    label: 'Personal data',
                    value: prompt.includesPersonalData ? 'Included' : 'Not declared',
                  ),
                  _DisclosureRow(
                    label: 'Payload size',
                    value: '${prompt.payloadSizeBytes} bytes',
                  ),
                  _DisclosureRow(
                    label: 'Payload SHA-256 prefix',
                    value: prompt.payloadSha256Prefix,
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Only this exact task payload is authorized. '
                    'Declining keeps it on the local route.',
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Keep local'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Approve this one request'),
            ),
          ],
        ),
      ) ??
      false;
}

class _DisclosureRow extends StatelessWidget {
  const _DisclosureRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelMedium),
          const SizedBox(height: 2),
          SelectableText(value),
        ],
      ),
    );
  }
}
