import 'package:flutter/material.dart';

import '../contacts/saved_contacts_screen.dart';
import '../emails/emails_screen.dart';
import '../integrated/noryx_gemini_settings_screen.dart';
import '../integrated/noryx_gmail_access_screen.dart';
import '../integrated/noryx_local_workspace_screen.dart';
import '../integrated/noryx_memory_screen.dart';
import '../integrated/noryx_model_manager_screen.dart';
import '../integrated/noryx_operating_agent_screen.dart';
import '../models/models_screen.dart';
import '../permissions/permissions_screen.dart';
import '../reminders/reminders_screen.dart';
import '../routines/routines_screen.dart';
import '../security/security_screen.dart';
import '../settings/settings_screen.dart';

class MoreScreen extends StatelessWidget {
  const MoreScreen({super.key});
  void _open(BuildContext context, Widget page) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('NORYX control centre')),
        body: ListView(
          padding: const EdgeInsets.all(14),
          children: [
            _Entry(
              icon: Icons.contacts_outlined,
              title: 'Quick Contacts',
              subtitle: 'Add personal names & aliases (e.g. Mummy) for fast verbal direct calling',
              onTap: () => _open(context, const SavedContactsScreen()),
            ),
            _Entry(
              icon: Icons.bolt_outlined,
              title: 'Operating agent (M016)',
              subtitle: 'Contacts, dialer, SMS composer, torch, app launch with confirmation & biometrics',
              onTap: () => _open(context, const NoryxOperatingAgentScreen()),
            ),
            _Entry(
              icon: Icons.notifications_active_outlined,
              title: 'Reminders',
              subtitle: 'Local scheduled notifications (inexact default, optional exact)',
              onTap: () => _open(context, const RemindersScreen()),
            ),
            _Entry(
              icon: Icons.folder_shared_outlined,
              title: 'Local workspace (M014)',
              subtitle: 'Native SQLite notes, recurring reminders, SAF PDF/DOCX extraction',
              onTap: () => _open(context, const NoryxLocalWorkspaceScreen()),
            ),
            _Entry(
              icon: Icons.psychology_outlined,
              title: 'Local memory (M014)',
              subtitle: 'User-controlled on-device memory store (never uploaded)',
              onTap: () => _open(context, const NoryxMemoryScreen()),
            ),
            _Entry(
              icon: Icons.model_training_outlined,
              title: 'Model manager (M013)',
              subtitle: 'Download & connect LLM, Wake Word, ASR, VAD, TTS & Speaker models',
              onTap: () => _open(context, const ModelsScreen()),
            ),
            _Entry(
              icon: Icons.inventory_2_outlined,
              title: 'Native model registry (M013)',
              subtitle: 'SHA-256 verified SAF import and active-lease deletion guard',
              onTap: () => _open(context, const NoryxModelManagerScreen(catalog: [])),
            ),
            _Entry(
              icon: Icons.security_outlined,
              title: 'Security (M011/M012)',
              subtitle: 'Encrypted speaker store status, wake-word diagnostic & policy boundaries',
              onTap: () => _open(context, const SecurityScreen()),
            ),
            _Entry(
              icon: Icons.tune,
              title: 'Permissions',
              subtitle: 'Review Android permissions and special access',
              onTap: () => _open(context, const PermissionsScreen()),
            ),
            _Entry(
              icon: Icons.cloud_outlined,
              title: 'Gemini (M015)',
              subtitle: 'Optional cloud integration with fresh per-task consent',
              onTap: () => _open(context, const SettingsScreen()),
            ),
            _Entry(
              icon: Icons.vpn_key_outlined,
              title: 'Gemini native vault (M015)',
              subtitle: 'Android Keystore secret vault & canonical payload consent gate',
              onTap: () => _open(context, const NoryxGeminiSettingsScreen()),
            ),
            _Entry(
              icon: Icons.mail_outline,
              title: 'Emails & Gmail OAuth (M015)',
              subtitle: 'Google Identity AuthorizationClient (read/compose scopes, no token to Dart)',
              onTap: () => _open(context, const NoryxGmailAccessScreen()),
            ),
            _Entry(
              icon: Icons.info_outline,
              title: 'Email boundary overview',
              subtitle: 'How Gmail OAuth differs from Gemini API access',
              onTap: () => _open(context, const EmailsScreen()),
            ),
            _Entry(
              icon: Icons.account_tree_outlined,
              title: 'Routines',
              subtitle: 'Requires reviewed action graph & confirmation policy',
              onTap: () => _open(context, const RoutinesScreen()),
            ),
          ],
        ),
      );
}

class _Entry extends StatelessWidget {
  const _Entry({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });
  final IconData icon;
  final String title, subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Card(
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          leading: Icon(icon, size: 24),
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(subtitle),
          trailing: const Icon(Icons.chevron_right),
          onTap: onTap,
        ),
      );
}
