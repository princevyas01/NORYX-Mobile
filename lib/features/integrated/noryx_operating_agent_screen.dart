import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/bridges/noryx_action_bridge.dart';

/// M016 Operating Agent console wired directly to [NoryxActionBridge].
///
/// Every action passes through native canonical payload hashing, explicit user
/// preview/confirmation, narrow runtime permission requests (`contacts`,
/// `torch`), and AndroidX BiometricPrompt auth-per-use where required.
class NoryxOperatingAgentScreen extends StatefulWidget {
  const NoryxOperatingAgentScreen({super.key});

  @override
  State<NoryxOperatingAgentScreen> createState() =>
      _NoryxOperatingAgentScreenState();
}

class _NoryxOperatingAgentScreenState extends State<NoryxOperatingAgentScreen> {
  final _bridge = NoryxActionBridge.instance;
  final _contactQuery = TextEditingController();
  final _phoneController = TextEditingController();
  final _messageController = TextEditingController();

  bool _busy = false;
  String? _status;
  bool _isError = false;
  List<Map<Object?, Object?>> _contacts = const [];

  @override
  void dispose() {
    _contactQuery.dispose();
    _phoneController.dispose();
    _messageController.dispose();
    super.dispose();
  }

  void _setStatus(String message, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _status = message;
      _isError = error;
    });
  }

  Future<bool> _ensurePermission(String feature, String title, String rationale) async {
    try {
      var res = await _bridge.requestPermissionFor(feature);
      if (res.granted) return true;
      if (res.requiresRationale) {
        if (!mounted) return false;
        final cont = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(title),
            content: Text(rationale),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Continue')),
            ],
          ),
        );
        if (cont != true) {
          _setStatus('$feature permission cancelled by user.');
          return false;
        }
        res = await _bridge.requestPermissionFor(feature, rationaleAcknowledged: true);
        if (res.granted) return true;
      }
      if (res.requiresSettings) {
        if (!mounted) return false;
        final open = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Permission required in Settings'),
            content: Text('$rationale\n\nOpen Android app settings to enable access?'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Open settings')),
            ],
          ),
        );
        if (open == true) await _bridge.openPermissionSettings();
        return false;
      }
      _setStatus('Permission not granted: ${res.status}', error: true);
      return false;
    } on PlatformException catch (e) {
      _setStatus('Permission check failed: ${e.message ?? e.code}', error: true);
      return false;
    }
  }

  Future<void> _searchContacts() async {
    final query = _contactQuery.text.trim();
    if (query.isEmpty) {
      _setStatus('Enter a contact name to search.', error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final granted = await _ensurePermission(
        'contacts',
        'Allow Contacts access?',
        'NORYX reads matching contact names and phone numbers locally only when you search contacts.',
      );
      if (!granted) return;
      final results = await _bridge.searchContacts(query);
      if (!mounted) return;
      setState(() => _contacts = results);
      _setStatus('Found ${results.length} matching contact(s).');
    } on PlatformException catch (e) {
      _setStatus('Contact search failed: ${e.message ?? e.code}', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _prepareAndConfirm(String kind, Map<String, Object?> payload, String preview) async {
    setState(() => _busy = true);
    try {
      final prepared = await _bridge.prepare(kind: kind, payload: payload, preview: preview);
      if (!mounted) {
        await _bridge.cancel(prepared);
        return;
      }
      final outcome = await confirmNoryxAction(context, prepared);
      if (outcome == null) {
        _setStatus('Action cancelled; one-use permit revoked.');
        return;
      }
      _setStatus('Result: $outcome');
    } on PlatformException catch (e) {
      _setStatus('Action failed (${e.code}): ${e.message ?? ""}', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleTorch(bool on) async {
    final granted = await _ensurePermission(
      'torch',
      'Allow Camera access for flashlight?',
      'Android requires CAMERA permission solely to toggle the device flashlight torch via CameraManager.',
    );
    if (!granted) return;
    await _prepareAndConfirm(
      'CHANGE_SYSTEM_SETTING',
      {'kind': on ? 'TORCH_ON' : 'TORCH_OFF'},
      on ? 'Turn device flashlight ON' : 'Turn device flashlight OFF',
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Operating agent (M016)')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_status != null)
            Card(
              color: _isError ? Colors.red.withValues(alpha: 0.16) : Colors.cyan.withValues(alpha: 0.12),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(_status!),
              ),
            ),
          if (_busy) const LinearProgressIndicator(),
          const SizedBox(height: 12),
          const Text('Device controls', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _busy ? null : () => _toggleTorch(true),
                icon: const Icon(Icons.flashlight_on),
                label: const Text('Torch ON'),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _toggleTorch(false),
                icon: const Icon(Icons.flashlight_off),
                label: const Text('Torch OFF'),
              ),
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _prepareAndConfirm(
                          'OPEN_APP',
                          {'kind': 'OPEN_APP', 'packageName': 'com.whatsapp'},
                          'Open WhatsApp',
                        ),
                icon: const Icon(Icons.open_in_new),
                label: const Text('Open WhatsApp'),
              ),
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _prepareAndConfirm(
                          'OPEN_APP',
                          {'kind': 'OPEN_APP', 'packageName': 'com.google.android.youtube'},
                          'Open YouTube',
                        ),
                icon: const Icon(Icons.play_circle_outline),
                label: const Text('Open YouTube'),
              ),
            ],
          ),
          const Divider(height: 28),
          const Text('Contact lookup (read-only, permission-gated)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _contactQuery,
                  decoration: const InputDecoration(labelText: 'Contact name'),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _busy ? null : _searchContacts,
                child: const Text('Search'),
              ),
            ],
          ),
          for (final c in _contacts)
            ListTile(
              dense: true,
              title: Text('${c['displayName'] ?? c['name'] ?? ''}'),
              subtitle: Text('${c['phoneNumber'] ?? c['number'] ?? ''}'),
              trailing: IconButton(
                icon: const Icon(Icons.dialpad),
                tooltip: 'Prepare dialer intent',
                onPressed: _busy
                    ? null
                    : () {
                        final num = '${c['phoneNumber'] ?? c['number'] ?? ''}';
                        final name = '${c['displayName'] ?? c['name'] ?? ''}';
                        _phoneController.text = num;
                        _prepareAndConfirm(
                          'DIAL_CONTACT',
                          {'kind': 'DIAL_CONTACT', 'phoneNumber': num},
                          'Open dialer for $name ($num)',
                        );
                      },
              ),
            ),
          const Divider(height: 28),
          const Text('Dialer / SMS composer (never silent)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 8),
          TextField(
            controller: _phoneController,
            onChanged: (_) => setState(() {}),
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(labelText: 'Phone number'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _messageController,
            decoration: const InputDecoration(labelText: 'Message body (for SMS composer)'),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _busy || _phoneController.text.trim().isEmpty
                    ? null
                    : () => _prepareAndConfirm(
                          'DIAL_CONTACT',
                          {'kind': 'DIAL_CONTACT', 'phoneNumber': _phoneController.text.trim()},
                          'Open Android dialer for ${_phoneController.text.trim()}',
                        ),
                icon: const Icon(Icons.call),
                label: const Text('Open Dialer'),
              ),
              OutlinedButton.icon(
                onPressed: _busy || _phoneController.text.trim().isEmpty
                    ? null
                    : () => _prepareAndConfirm(
                          'SEND_MESSAGE',
                          {
                            'kind': 'SEND_MESSAGE',
                            'phoneNumber': _phoneController.text.trim(),
                            'body': _messageController.text,
                          },
                          'Open SMS composer for ${_phoneController.text.trim()}',
                        ),
                icon: const Icon(Icons.sms_outlined),
                label: const Text('Compose SMS'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          const Text(
            'Security policy: voice matching cannot authorize actions. Calls use ACTION_DIAL, '
            'messages use the system composer, and sensitive operations require Android BiometricPrompt.',
            style: TextStyle(fontSize: 12, height: 1.4),
          ),
        ],
      ),
    );
  }
}
