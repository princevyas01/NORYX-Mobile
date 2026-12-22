import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/storage/noryx_database.dart';
import '../../core/theme/noryx_theme.dart';

/// In-app Quick Contacts list stored privately in local SQLite (`saved_contacts`).
///
/// When the user says "Call Mummy", NORYX checks this list FIRST — avoiding
/// Android ContactsContract keyword scans and placing direct ACTION_CALL calls
/// immediately after a single verbal/tap confirmation (when CALL_PHONE is granted).
class SavedContactsScreen extends StatefulWidget {
  const SavedContactsScreen({super.key});

  @override
  State<SavedContactsScreen> createState() => _SavedContactsScreenState();
}

class _SavedContactsScreenState extends State<SavedContactsScreen> {
  List<SavedContact> _contacts = const [];
  bool _loading = true;
  bool _hasCallPhone = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final contacts = await NoryxDatabase.instance.listSavedContacts();
    final callStatus = await Permission.phone.status;
    if (!mounted) return;
    setState(() {
      _contacts = contacts;
      _hasCallPhone = callStatus.isGranted;
      _loading = false;
    });
  }

  Future<void> _requestCallPermission() async {
    final res = await Permission.phone.request();
    if (!mounted) return;
    setState(() {
      _hasCallPhone = res.isGranted;
      _status = res.isGranted
          ? 'Direct call permission granted. Saved contacts can now be called right after confirmation (no dialer detour).'
          : 'Permission denied. NORYX will safely fall back to opening the dialer.';
    });
  }

  Future<void> _editContact([SavedContact? existing]) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final aliasCtrl = TextEditingController(text: existing?.aliases ?? '');
    final phoneCtrl = TextEditingController(text: existing?.phoneNumber ?? '');
    var allowDirect = existing?.directCallAllowed ?? true;
    String? err;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: Text(existing == null ? 'Add Quick Contact' : 'Edit Quick Contact'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Name (e.g. Mummy)',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: aliasCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Voice aliases (comma-separated)',
                    hintText: 'e.g. mom, maa, amma',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: phoneCtrl,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Phone number',
                    hintText: '+9198XXXXXXXX',
                  ),
                ),
                const SizedBox(height: 10),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Direct call after confirmation', style: TextStyle(fontSize: 13)),
                  subtitle: const Text(
                    'Places the call directly without opening the dialer when you say Yes or tap Call.',
                    style: TextStyle(fontSize: 11),
                  ),
                  value: allowDirect,
                  onChanged: (v) => setDialog(() => allowDirect = v),
                ),
                if (err != null) ...[
                  const SizedBox(height: 6),
                  Text(err!, style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                try {
                  await NoryxDatabase.instance.saveSavedContact(
                    id: existing?.id,
                    name: nameCtrl.text,
                    aliases: aliasCtrl.text,
                    phoneNumber: phoneCtrl.text,
                    directCallAllowed: allowDirect,
                  );
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } catch (e) {
                  setDialog(() => err = e.toString());
                }
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    aliasCtrl.dispose();
    phoneCtrl.dispose();
    if (saved == true) {
      await _load();
    }
  }

  Future<void> _delete(SavedContact contact) async {
    await NoryxDatabase.instance.deleteSavedContact(contact.id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Quick Contacts')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _editContact(),
        icon: const Icon(Icons.person_add_alt_1),
        label: const Text('Add contact'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 92),
              children: [
                Card(
                  color: _hasCallPhone
                      ? NoryxTheme.success.withValues(alpha: 0.08)
                      : NoryxTheme.solarSoft,
                  child: ListTile(
                    leading: Icon(
                      _hasCallPhone ? Icons.call : Icons.perm_phone_msg_outlined,
                      color: _hasCallPhone ? NoryxTheme.success : NoryxTheme.goldInk,
                    ),
                    title: Text(
                      _hasCallPhone ? 'Direct calling enabled' : 'Direct calling permission needed',
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                    ),
                    subtitle: Text(
                      _hasCallPhone
                          ? 'Saying "Call Mummy" checks ONLY this list first, asks "Yes or No" verbally, and places the call directly.'
                          : 'Grant Phone Calls permission to call saved contacts directly after verbal Yes/No confirmation (instead of opening the dialer).',
                      style: const TextStyle(fontSize: 12, height: 1.35),
                    ),
                    trailing: _hasCallPhone
                        ? const Icon(Icons.check_circle, color: NoryxTheme.success)
                        : FilledButton(
                            onPressed: _requestCallPermission,
                            child: const Text('Grant'),
                          ),
                  ),
                ),
                if (_status != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(_status!, style: const TextStyle(color: NoryxTheme.cyan, fontSize: 12)),
                  ),
                const SizedBox(height: 8),
                if (_contacts.isEmpty)
                  const Card(
                    child: Padding(
                      padding: EdgeInsets.all(20),
                      child: Text(
                        'No Quick Contacts added yet.\n\n'
                        'Tap "Add contact" below to save names like "Mummy" (with aliases like "mom, maa") '
                        'and NORYX will match them instantly without scanning your whole phonebook.',
                        style: TextStyle(height: 1.45, color: NoryxTheme.inkSecondary),
                      ),
                    ),
                  )
                else
                  ..._contacts.map(
                    (c) => Card(
                      child: ListTile(
                        leading: const CircleAvatar(
                          backgroundColor: NoryxTheme.solarSoft,
                          child: Icon(Icons.person, color: NoryxTheme.ink),
                        ),
                        title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: Text(
                          '${c.phoneNumber}'
                          '${c.aliases.isNotEmpty ? "\nAliases: ${c.aliases}" : ""}'
                          '${c.directCallAllowed ? " · Direct call" : " · Dialer only"}',
                          style: const TextStyle(fontSize: 12, height: 1.35),
                        ),
                        isThreeLine: c.aliases.isNotEmpty,
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Edit',
                              icon: const Icon(Icons.edit_outlined),
                              onPressed: () => _editContact(c),
                            ),
                            IconButton(
                              tooltip: 'Delete',
                              icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                              onPressed: () => _delete(c),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
