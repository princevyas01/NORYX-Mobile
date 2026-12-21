import 'package:flutter/material.dart';

import '../emails/emails_screen.dart';
import '../models/models_screen.dart';
import '../permissions/permissions_screen.dart';
import '../reminders/reminders_screen.dart';
import '../routines/routines_screen.dart';
import '../security/security_screen.dart';
import '../settings/settings_screen.dart';

class MoreScreen extends StatelessWidget {
  const MoreScreen({super.key});
  void _open(BuildContext context, Widget page) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('NORYX control centre')), body: ListView(padding: const EdgeInsets.all(14), children: [
    _Entry(icon: Icons.notifications_active_outlined, title: 'Reminders', subtitle: 'Local scheduled notifications', onTap: () => _open(context, const RemindersScreen())),
    _Entry(icon: Icons.model_training_outlined, title: 'Model manager', subtitle: 'Import local model files; verify compatibility separately', onTap: () => _open(context, const ModelsScreen())),
    _Entry(icon: Icons.security_outlined, title: 'Security', subtitle: 'Owner verification status and security boundaries', onTap: () => _open(context, const SecurityScreen())),
    _Entry(icon: Icons.tune, title: 'Permissions', subtitle: 'Review Android permissions and special access', onTap: () => _open(context, const PermissionsScreen())),
    _Entry(icon: Icons.cloud_outlined, title: 'Gemini', subtitle: 'Optional cloud integration with fresh consent per task', onTap: () => _open(context, const SettingsScreen())),
    _Entry(icon: Icons.mail_outline, title: 'Emails', subtitle: 'Gmail OAuth not connected', onTap: () => _open(context, const EmailsScreen())),
    _Entry(icon: Icons.account_tree_outlined, title: 'Routines', subtitle: 'Not yet implemented', onTap: () => _open(context, const RoutinesScreen())),
  ]));
}

class _Entry extends StatelessWidget {
  const _Entry({required this.icon, required this.title, required this.subtitle, required this.onTap});
  final IconData icon; final String title, subtitle; final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Card(child: ListTile(contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8), leading: Icon(icon, size: 24), title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)), subtitle: Text(subtitle), trailing: const Icon(Icons.chevron_right), onTap: onTap));
}
