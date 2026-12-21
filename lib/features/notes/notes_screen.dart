import 'package:flutter/material.dart';

import '../../core/storage/noryx_database.dart';
import '../../core/theme/noryx_theme.dart';

class NotesScreen extends StatefulWidget {
  const NotesScreen({super.key});
  @override
  State<NotesScreen> createState() => _NotesScreenState();
}

class _NotesScreenState extends State<NotesScreen> {
  final _search = TextEditingController();
  Future<List<Map<String, Object?>>>? _notes;
  @override
  void initState() { super.initState(); _refresh(); }
  @override
  void dispose() { _search.dispose(); super.dispose(); }
  void _refresh() => setState(() => _notes = NoryxDatabase.instance.searchNotes(_search.text));

  Future<void> _edit({Map<String, Object?>? note}) async {
    final title = TextEditingController(text: note?['title'] as String? ?? '');
    final body = TextEditingController(text: note?['body'] as String? ?? '');
    final save = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: Text(note == null ? 'New note' : 'Edit note'),
      content: SizedBox(width: 420, child: Column(mainAxisSize: MainAxisSize.min, children: [TextField(controller: title, decoration: const InputDecoration(labelText: 'Title')), const SizedBox(height: 10), TextField(controller: body, minLines: 4, maxLines: 9, decoration: const InputDecoration(labelText: 'Note'))])),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save'))],
    ));
    if (save == true) {
      await NoryxDatabase.instance.saveNote(id: note?['id'] as int?, title: title.text, body: body.text);
      if (mounted) _refresh();
    }
    title.dispose(); body.dispose();
  }

  Future<void> _delete(int id) async {
    final yes = await showDialog<bool>(context: context, builder: (context) => AlertDialog(title: const Text('Delete note?'), content: const Text('This removes the note from local storage.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete'))]));
    if (yes == true) {
      await NoryxDatabase.instance.deleteNote(id);
      if (mounted) _refresh();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Local notes'), actions: [IconButton(onPressed: () => _edit(), icon: const Icon(Icons.add))]),
    body: Padding(padding: const EdgeInsets.all(16), child: Column(children: [
      TextField(controller: _search, onChanged: (_) => _refresh(), decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search titles and note content')),
      const SizedBox(height: 14),
      Expanded(child: FutureBuilder<List<Map<String, Object?>>>(future: _notes, builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
        if (snapshot.hasError) return Center(child: Text('Notes could not be loaded: ${snapshot.error}'));
        final notes = snapshot.data ?? const [];
        if (notes.isEmpty) return const Center(child: Text('No notes yet. Create a local note to get started.', style: TextStyle(color: NoryxTheme.muted)));
        return ListView.separated(itemCount: notes.length, separatorBuilder: (_, __) => const SizedBox(height: 8), itemBuilder: (context, index) {
          final note = notes[index];
          return Card(child: ListTile(title: Text('${note['title']}'.isEmpty ? 'Untitled' : '${note['title']}', style: const TextStyle(fontWeight: FontWeight.w700)), subtitle: Text('${note['body']}', maxLines: 3, overflow: TextOverflow.ellipsis), onTap: () => _edit(note: note), trailing: IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => _delete(note['id'] as int))));
        });
      })),
    ])),
    floatingActionButton: FloatingActionButton.extended(onPressed: () => _edit(), icon: const Icon(Icons.add), label: const Text('New note')),
  );
}
