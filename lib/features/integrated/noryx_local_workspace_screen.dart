import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/bridges/noryx_local_data_bridge.dart';

/// Local-only workspace UI. It does not upload notes or document contents.
class NoryxLocalWorkspaceScreen extends StatefulWidget {
  const NoryxLocalWorkspaceScreen({super.key});

  @override
  State<NoryxLocalWorkspaceScreen> createState() =>
      _NoryxLocalWorkspaceScreenState();
}

class _NoryxLocalWorkspaceScreenState extends State<NoryxLocalWorkspaceScreen>
    with SingleTickerProviderStateMixin {
  final _api = NoryxLocalDataBridge.instance;
  late final TabController _tabs;
  bool _busy = false;
  String? _error;
  List<NoryxNote> _notes = const [];
  List<NoryxReminder> _reminders = const [];
  List<NoryxDocumentGrant> _documents = const [];
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _search.addListener(_loadNotes);
    _refreshAll();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _search
      ..removeListener(_loadNotes)
      ..dispose();
    super.dispose();
  }

  Future<void> _refreshAll() async {
    if (mounted) setState(() => _busy = true);
    try {
      final results = await Future.wait([
        _search.text.trim().isEmpty
            ? _api.listNotes()
            : _api.searchNotes(_search.text.trim()),
        _api.reminders(),
        _api.documents(),
      ]);
      if (!mounted) return;
      setState(() {
        _notes = results[0] as List<NoryxNote>;
        _reminders = results[1] as List<NoryxReminder>;
        _documents = results[2] as List<NoryxDocumentGrant>;
        _error = null;
      });
    } catch (failure) {
      if (mounted) setState(() => _error = _message(failure));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadNotes() async {
    final query = _search.text.trim();
    if (query.isEmpty) {
      await _refreshNotesAll();
      return;
    }
    try {
      final notes = await _api.searchNotes(query);
      if (mounted) setState(() => _notes = notes);
    } catch (failure) {
      if (mounted) setState(() => _error = _message(failure));
    }
  }

  Future<void> _refreshNotesAll() async {
    try {
      final notes = await _api.listNotes();
      if (mounted) setState(() => _notes = notes);
    } catch (_) {
      // Empty-query UX is handled with an explicit prompt until the bridge
      // exposes a dedicated listNotes endpoint.
      if (mounted) setState(() => _notes = const []);
    }
  }

  Future<void> _run(Future<void> Function() task) async {
    if (_busy || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await task();
    } catch (failure) {
      if (mounted) setState(() => _error = _message(failure));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editNote([NoryxNote? existing]) async {
    final title = TextEditingController(text: existing?.title ?? '');
    final body = TextEditingController(text: existing?.body ?? '');
    final save = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(existing == null ? 'New note' : 'Edit note'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: title,
                maxLength: 200,
                decoration: const InputDecoration(labelText: 'Title'),
              ),
              TextField(
                controller: body,
                minLines: 4,
                maxLines: 9,
                maxLength: 200000,
                decoration: const InputDecoration(labelText: 'Note'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Save locally'),
          ),
        ],
      ),
    );
    if (save == true && title.text.trim().isNotEmpty) {
      await _run(() async {
        if (existing == null) {
          await _api.createNote(title.text.trim(), body.text);
        } else {
          await _api.updateNote(existing, title.text.trim(), body.text);
        }
        await _refreshNotesAll();
      });
    }
    title.dispose();
    body.dispose();
  }

  Future<void> _createReminder() async {
    final title = TextEditingController();
    final details = TextEditingController();
    DateTime due = DateTime.now().add(const Duration(hours: 1));
    final create = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          title: const Text('New reminder'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: title,
                  maxLength: 200,
                  decoration: const InputDecoration(labelText: 'Title'),
                ),
                TextField(
                  controller: details,
                  maxLength: 4000,
                  decoration: const InputDecoration(labelText: 'Details'),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        MaterialLocalizations.of(context)
                            .formatFullDate(due),
                      ),
                    ),
                    TextButton(
                      onPressed: () async {
                        final selectedDate = await showDatePicker(
                          context: context,
                          initialDate: due,
                          firstDate: DateTime.now(),
                          lastDate: DateTime.now().add(
                            const Duration(days: 3650),
                          ),
                        );
                        if (selectedDate == null || !context.mounted) return;
                        final selectedTime = await showTimePicker(
                          context: context,
                          initialTime: TimeOfDay.fromDateTime(due),
                        );
                        if (selectedTime == null) return;
                        refresh(() {
                          due = DateTime(
                            selectedDate.year,
                            selectedDate.month,
                            selectedDate.day,
                            selectedTime.hour,
                            selectedTime.minute,
                          );
                        });
                      },
                      child: const Text('Change'),
                    ),
                  ],
                ),
                Text(
                  TimeOfDay.fromDateTime(due).format(context),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Create'),
            ),
          ],
        ),
      ),
    );
    if (create == true && title.text.trim().isNotEmpty) {
      await _run(() async {
        await _api.createReminder(
          title: title.text.trim(),
          details: details.text,
          dueAt: due,
        );
        await _refreshAll();
      });
    }
    title.dispose();
    details.dispose();
  }

  Future<void> _pickDocument() async {
    await _run(() async {
      await _api.pickDocument();
      await _refreshAll();
    });
  }

  Future<void> _showDocument(NoryxDocumentGrant document) async {
    try {
      final text = await _api.textPreview(document);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(document.displayName),
          content: SizedBox(
            width: 600,
            child: SingleChildScrollView(child: SelectableText(text)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } catch (failure) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_message(failure))),
      );
    }
  }

  String _message(Object error) {
    if (error is PlatformException) {
      return error.message ?? error.code;
    }
    return error.toString();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Local workspace'),
        bottom: TabBar(
          controller: _tabs,
          tabs: const [
            Tab(text: 'Notes'),
            Tab(text: 'Reminders'),
            Tab(text: 'Documents'),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _busy ? null : _refreshAll,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_error != null)
            MaterialBanner(
              content: Text(_error!),
              actions: [
                TextButton(
                  onPressed: () => setState(() => _error = null),
                  child: const Text('Dismiss'),
                ),
              ],
            ),
          if (_busy) const LinearProgressIndicator(),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                _notesTab(),
                _remindersTab(),
                _documentsTab(),
              ],
            ),
          ),
        ],
      ),
      floatingActionButton: AnimatedBuilder(
        animation: _tabs,
        builder: (context, _) => FloatingActionButton.extended(
          onPressed: _busy
              ? null
              : switch (_tabs.index) {
                  0 => () => _editNote(),
                  1 => _createReminder,
                  _ => _pickDocument,
                },
          icon: Icon(switch (_tabs.index) {
            0 => Icons.note_add_outlined,
            1 => Icons.alarm_add,
            _ => Icons.file_open,
          }),
          label: Text(switch (_tabs.index) {
            0 => 'New note',
            1 => 'New reminder',
            _ => 'Add document',
          }),
        ),
      ),
    );
  }

  Widget _notesTab() => Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              controller: _search,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search local notes',
                border: OutlineInputBorder(),
              ),
            ),
          ),
          Expanded(
            child: _notes.isEmpty
                ? const Center(child: Text('No matching notes'))
                : ListView.separated(
                    itemCount: _notes.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final note = _notes[index];
                      return ListTile(
                        title: Text(note.title),
                        subtitle: Text(
                          note.body,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => _editNote(note),
                        trailing: IconButton(
                          tooltip: 'Delete note',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => _run(() async {
                            await _api.deleteNote(note.id);
                            await _refreshNotesAll();
                          }),
                        ),
                      );
                    },
                  ),
          ),
        ],
      );

  Widget _remindersTab() => _reminders.isEmpty
      ? const Center(child: Text('No pending reminders'))
      : ListView.separated(
          itemCount: _reminders.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (context, index) {
            final reminder = _reminders[index];
            final due = DateTime.fromMillisecondsSinceEpoch(
              reminder.dueAtEpochMs,
            );
            return ListTile(
              leading: IconButton(
                tooltip: 'Complete reminder',
                onPressed: () => _run(() async {
                  await _api.completeReminder(reminder);
                  await _refreshAll();
                }),
                icon: const Icon(Icons.check_circle_outline),
              ),
              title: Text(reminder.title),
              subtitle: Text(
                '${MaterialLocalizations.of(context).formatMediumDate(due)}'
                ' · ${TimeOfDay.fromDateTime(due).format(context)}'
                '${reminder.precision == 'INEXACT_FALLBACK' ? ' · approximate timing' : ''}',
              ),
              trailing: IconButton(
                tooltip: 'Delete reminder',
                onPressed: () => _run(() async {
                  await _api.deleteReminder(reminder);
                  await _refreshAll();
                }),
                icon: const Icon(Icons.delete_outline),
              ),
            );
          },
        );

  Widget _documentsTab() => _documents.isEmpty
      ? const Center(child: Text('No linked documents'))
      : ListView.separated(
          itemCount: _documents.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (context, index) {
            final document = _documents[index];
            return ListTile(
              leading: const Icon(Icons.description_outlined),
              title: Text(document.displayName),
              subtitle: Text(document.mimeType),
              onTap: () => _showDocument(document),
              trailing: IconButton(
                tooltip: 'Remove document access',
                onPressed: () => _run(() async {
                  await _api.removeDocument(document);
                  await _refreshAll();
                }),
                icon: const Icon(Icons.link_off),
              ),
            );
          },
        );
}
