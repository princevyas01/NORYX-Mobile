import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/bridges/noryx_gmail_bridge.dart';

/// A self-contained Gmail access panel. Insert it into the authentic NORYX
/// settings/navigation structure after reviewing the existing visual system.
class NoryxGmailAccessScreen extends StatefulWidget {
  const NoryxGmailAccessScreen({super.key});

  @override
  State<NoryxGmailAccessScreen> createState() =>
      _NoryxGmailAccessScreenState();
}

class _NoryxGmailAccessScreenState extends State<NoryxGmailAccessScreen> {
  bool _busy = false;
  bool _providerReady = false;
  bool _readGrantedThisSession = false;
  bool _composeGrantedThisSession = false;
  String? _notice;
  bool _isError = false;

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  Future<void> _loadStatus() async {
    try {
      final status = await NoryxGmailBridge.instance.status();
      if (!mounted) return;
      setState(() {
        _providerReady = status['oauthProviderImplementationPresent'] == true;
      });
    } on PlatformException catch (error) {
      _setNotice(error.message ?? error.code, error: true);
    }
  }

  Future<void> _connect({required bool compose}) async {
    setState(() {
      _busy = true;
      _notice = null;
      _isError = false;
    });
    try {
      if (compose) {
        await NoryxGmailBridge.instance.connectCompose();
      } else {
        await NoryxGmailBridge.instance.connectRead();
      }
      if (!mounted) return;
      setState(() {
        if (compose) {
          _composeGrantedThisSession = true;
        } else {
          _readGrantedThisSession = true;
        }
        _notice = compose
            ? 'Gmail read and draft permissions were granted.'
            : 'Gmail read permission was granted.';
      });
    } on PlatformException catch (error) {
      _setNotice(error.message ?? error.code, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Disconnect Gmail?'),
        content: const Text(
          'NORYX will ask Google to revoke this app’s Google API grants. '
          'You will need to grant access again before using Gmail features.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Keep connected'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Disconnect'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      await NoryxGmailBridge.instance.disconnect();
      if (!mounted) return;
      setState(() {
        _readGrantedThisSession = false;
        _composeGrantedThisSession = false;
        _notice = 'Google access revocation completed.';
      });
    } on PlatformException catch (error) {
      _setNotice(error.message ?? error.code, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _setNotice(String value, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _notice = value;
      _isError = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Gmail access (M015)')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
        Text('Gmail integration', style: theme.textTheme.headlineSmall),
        const SizedBox(height: 8),
        Text(
          'Gmail remains disconnected until you explicitly grant the '
          'permissions required by a feature.',
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 20),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.mail_outline),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        _providerReady
                            ? 'Google authorization adapter loaded'
                            : 'Google authorization adapter unavailable',
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'The Android OAuth adapter is present, but the owner’s '
                  'Google Cloud OAuth client, package signing fingerprints '
                  'and restricted-scope verification have not been validated '
                  'in this build. Connection may fail until those are configured.',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                _permissionRow(
                  context,
                  'Read and search email',
                  'gmail.readonly',
                  _readGrantedThisSession,
                ),
                const SizedBox(height: 8),
                _permissionRow(
                  context,
                  'Create and manage drafts',
                  'gmail.compose (also permits send)',
                  _composeGrantedThisSession,
                ),
                const SizedBox(height: 12),
                Text(
                  'NORYX does not persist OAuth bearer tokens or expose them '
                  'to Flutter. Tokens are requested by native code for each '
                  'Gmail operation and used only in that operation.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _busy || !_providerReady
              ? null
              : () => _connect(compose: false),
          icon: const Icon(Icons.mark_email_read_outlined),
          label: const Text('Enable read and search'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _busy || !_providerReady
              ? null
              : () => _connect(compose: true),
          icon: const Icon(Icons.edit_outlined),
          label: const Text('Enable draft creation'),
        ),
        const SizedBox(height: 8),
        TextButton.icon(
          onPressed: _busy ? null : _disconnect,
          icon: const Icon(Icons.link_off),
          label: const Text('Disconnect Gmail'),
        ),
        if (_busy) ...[
          const SizedBox(height: 12),
          const LinearProgressIndicator(),
        ],
        if (_notice != null) ...[
          const SizedBox(height: 12),
          Container(
            decoration: BoxDecoration(
              color: _isError
                  ? colors.errorContainer
                  : colors.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
            padding: const EdgeInsets.all(12),
            child: Text(
              _notice!,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: _isError ? colors.onErrorContainer : colors.onSurface,
              ),
            ),
          ),
        ],
        const SizedBox(height: 20),
        Text('Data handling', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        const Text(
          'Email content is retrieved only after a user action. Message bodies '
          'are processed locally by NORYX after retrieval. No email is sent by '
          'this screen. Sending must use the separate M016 action preview and '
          'confirmation flow.',
        ),
        const SizedBox(height: 8),
        Text(
          'Google classifies gmail.readonly and gmail.compose as restricted '
          'scopes. The compose grant itself permits sending at the API level. '
          'NORYX must keep that capability behind the M016 native one-use '
          'authorization, preview and explicit confirmation. Public '
          'distribution may require OAuth verification and additional policy review.',
          style: theme.textTheme.bodySmall,
        ),
        ],
      ),
    );
  }

  Widget _permissionRow(
    BuildContext context,
    String title,
    String scope,
    bool granted,
  ) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          granted ? Icons.check_circle_outline : Icons.radio_button_unchecked,
          size: 20,
          color: granted ? colors.primary : colors.onSurfaceVariant,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title),
              Text(scope, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
        Text(
          granted ? 'Granted' : 'Not granted',
          style: Theme.of(context).textTheme.labelSmall,
        ),
      ],
    );
  }
}
