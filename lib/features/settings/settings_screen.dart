import 'dart:math';

import 'package:flutter/material.dart';

import '../../core/services/gemini_service.dart';
import '../../core/storage/secure_store.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _key = TextEditingController();
  final _model = TextEditingController();
  bool _hasKey = false;
  bool _geminiEnabled = false;
  bool _loading = true;
  String _status = 'LOCAL ONLY. Gemini is disabled until explicitly enabled.';
  List<String> _models = const [];
  final _service = GeminiService();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _key.dispose();
    _model.dispose();
    _service.close();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final key = await _service.hasKey();
      final enabled = await _service.isEnabled();
      final model = await SecureStore.instance.readGeminiModel();
      if (!mounted) return;
      setState(() {
        _hasKey = key;
        _geminiEnabled = enabled;
        _model.text = model;
        _loading = false;
        _status = enabled
            ? 'Gemini integration enabled. Every network operation still requires separate approval.'
            : 'LOCAL ONLY. Gemini integration is disabled.';
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _status = 'Secure storage could not be opened: $error';
          _loading = false;
          _geminiEnabled = false;
        });
      }
    }
  }

  Future<void> _setGeminiEnabled(bool value) async {
    if (!value) {
      try {
        await _service.setEnabled(false);
        if (mounted) {
          setState(() {
            _geminiEnabled = false;
            _models = const [];
            _status = 'Gemini disabled. Future validation and generation requests are blocked.';
          });
        }
      } catch (error) {
        if (mounted) setState(() => _status = 'Could not disable Gemini: $error');
      }
      return;
    }

    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Enable optional Gemini integration?'),
        content: const Text(
          'This only enables the integration setting. It does not authorize sending task data. '
          'API-key validation will require its own confirmation, and every task sent for Gemini '
          'will require a separate dialog showing the exact text and destination. Local processing remains the default.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep disabled')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Enable integration')),
        ],
      ),
    );
    if (!mounted || approved != true) return;

    try {
      await _service.setEnabled(true);
      if (mounted) {
        setState(() {
          _geminiEnabled = true;
          _status = 'Gemini enabled. No task data has been sent. Each network operation still requires its own approval.';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = 'Could not enable Gemini: $error');
    }
  }

  Future<void> _save() async {
    try {
      final enteredKey = _key.text.trim();
      final selectedModel = _model.text.trim();
      if (enteredKey.isEmpty && !_hasKey) {
        throw ArgumentError('Enter an API key first.');
      }
      if (selectedModel.isNotEmpty && !_models.contains(selectedModel)) {
        throw ArgumentError('Validate the key and select a model from the returned list first.');
      }
      if (enteredKey.isNotEmpty) await _service.saveKey(enteredKey);
      if (selectedModel.isNotEmpty) await _service.setModel(selectedModel);
      if (!mounted) return;
      _key.clear();
      if (mounted) {
        setState(() {
          _hasKey = true;
          _status = selectedModel.isEmpty
              ? 'API key saved securely. Enable Gemini, validate the key and select a supported model before requesting cloud assistance.'
              : 'API key and model preference saved. No inference request has been sent.';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = '$error');
    }
  }

  Future<void> _validate() async {
    if (!_geminiEnabled) {
      setState(() => _status = 'Enable Gemini integration before validating the key. No network request was made.');
      return;
    }

    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Validate Gemini API key?'),
        content: const Text(
          'This sends the API key in an HTTPS header to Google’s Gemini Models API and requests '
          'the list of models available to this key. It does not send your task text or generate a response. Continue?',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Send validation request')),
        ],
      ),
    );
    if (!mounted || approved != true) return;

    setState(() => _status = 'Checking available Gemini models…');
    try {
      if (_key.text.trim().isNotEmpty) {
        await _service.saveKey(_key.text);
        if (!mounted) return;
        _key.clear();
        _hasKey = true;
      }
      final items = await _service.validateKeyAndListModels(
        consent: GeminiValidationConsent(
          requestId: 'validate-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}',
          approvedAt: DateTime.now(),
        ),
      );
      if (mounted) {
        setState(() {
          _models = items;
          if (_model.text.isNotEmpty && !items.contains(_model.text.trim())) _model.clear();
          _status = items.isEmpty
              ? 'The key reached the Models API, but no generateContent model was returned for this account.'
              : 'Key accepted. Select a model below. This does not guarantee generation access for every model.';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = '$error');
    }
  }

  Future<void> _remove() async {
    await _service.removeKey();
    if (!mounted) return;
    _key.clear();
    _model.clear();
    if (mounted) {
      setState(() {
        _hasKey = false;
        _geminiEnabled = false;
        _status = 'API key and model removed. Gemini integration disabled.';
        _models = const [];
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));

    return Scaffold(
      appBar: AppBar(title: const Text('Gemini settings')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Card(
            child: Padding(
              padding: EdgeInsets.all(15),
              child: Text(
                'LOCAL ONLY is the default. Enabling Gemini is not consent to send task data. '
                'Every Gemini task must show a fresh consent dialog containing the exact data and destination.',
                style: TextStyle(height: 1.4),
              ),
            ),
          ),
          const SizedBox(height: 12),
          SwitchListTile.adaptive(
            contentPadding: const EdgeInsets.symmetric(horizontal: 14),
            title: const Text('Enable Gemini integration'),
            subtitle: Text(_geminiEnabled
                ? 'Enabled. Each validation or task still requires separate approval.'
                : 'Disabled. Gemini network requests are blocked.'),
            value: _geminiEnabled,
            onChanged: _setGeminiEnabled,
          ),
          const SizedBox(height: 8),
          ListTile(
            title: const Text('Configuration'),
            subtitle: Text(_hasKey ? 'API key saved in secure storage' : 'No API key saved'),
            leading: Icon(_hasKey ? Icons.key : Icons.key_off),
          ),
          TextField(
            controller: _key,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(labelText: 'Gemini API key', hintText: 'Paste key to add or update'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _model,
            decoration: const InputDecoration(labelText: 'Model id', hintText: 'Validate the key, select a returned model, then save'),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton(onPressed: _save, child: const Text('Save securely')),
              OutlinedButton(onPressed: _geminiEnabled ? _validate : null, child: const Text('Validate key')),
              TextButton(onPressed: _hasKey ? _remove : null, child: const Text('Remove key')),
            ],
          ),
          const SizedBox(height: 12),
          Text(_status, style: const TextStyle(height: 1.4)),
          if (_models.isNotEmpty) ...[
            const SizedBox(height: 10),
            const Text('Models supporting generateContent'),
            ..._models.map((model) => ListTile(
                  dense: true,
                  title: Text(model),
                  trailing: TextButton(onPressed: () => setState(() => _model.text = model), child: const Text('Select')),
                )),
          ],
          const SizedBox(height: 12),
          const Text(
            'Privacy: saving a key does not send it. Validation sends the key only after a separate confirmation. '
            'Task generation sends only the exact text displayed in its per-request consent dialog. '
            'Disabling Gemini blocks subsequent validation and generation requests.',
            style: TextStyle(fontSize: 12, color: Color(0xFF525049), height: 1.4),
          ),
        ],
      ),
    );
  }
}
