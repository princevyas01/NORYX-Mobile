import 'package:flutter/material.dart';

import '../../core/storage/noryx_database.dart';

/// M014 user-controlled local persistent memory store (strictly on-device SQLite).
class NoryxMemoryScreen extends StatefulWidget {
  const NoryxMemoryScreen({super.key});

  @override
  State<NoryxMemoryScreen> createState() => _NoryxMemoryScreenState();
}

class _NoryxMemoryScreenState extends State<NoryxMemoryScreen> {
  final _search = TextEditingController();
  List<Map<String, Object?>> _items = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final rows = await NoryxDatabase.instance.searchMemories(_search.text);
      if (!mounted) return;
      setState(() {
        _items = rows;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '$e';
          _loading = false;
        });
      }
    }
  }

  Future<void> _edit({Map<String, Object?>? existing}) async {
    final keyCtrl = TextEditingController(text: existing?['key']?.toString() ?? '');
    final valueCtrl = TextEditingController(text: existing?['value']?.toString() ?? '');
    final catCtrl = TextEditingController(text: existing?['category']?.toString() ?? 'general');
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? 'Add local memory' : 'Edit local memory'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: keyCtrl, decoration: const InputDecoration(labelText: 'Key / label')),
            TextField(controller: valueCtrl, maxLines: 3, decoration: const InputDecoration(labelText: 'Value')),
            TextField(controller: catCtrl, decoration: const InputDecoration(labelText: 'Category')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    if (saved == true) {
      await NoryxDatabase.instance.saveMemory(
        id: existing?['id'] as int?,
        key: keyCtrl.text,
        value: valueCtrl.text,
        category: catCtrl.text.trim().isEmpty ? 'general' : catCtrl.text.trim(),
      );
      await _refresh();
    }
    keyCtrl.dispose();
    valueCtrl.dispose();
    catCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Local memory (M014)'),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete_sweep_outlined),
            tooltip: 'Clear all memories',
            onPressed: _items.isEmpty
                ? null
                : () async {
                    final yes = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('Delete all local memories?'),
                        content: const Text('This permanently erases all stored memory items on this device.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete all')),
                        ],
                      ),
                    );
                    if (yes == true) {
                      await NoryxDatabase.instance.clearAllMemories();
                      await _refresh();
                    }
                  },
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _edit(),
        child: const Icon(Icons.add),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: _search,
              onChanged: (_) => _refresh(),
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                labelText: 'Search local memories (never uploaded)',
              ),
            ),
          ),
          if (_error != null) Padding(padding: const EdgeInsets.all(12), child: Text(_error!)),
          if (_loading) const LinearProgressIndicator(),
          Expanded(
            child: _items.isEmpty
                ? const Center(child: Text('No local memories stored yet.'))
                : ListView.builder(
                    itemCount: _items.length,
                    itemBuilder: (ctx, i) {
                      final item = _items[i];
                      final id = item['id'] as int;
                      return Card(
                        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                        child: ListTile(
                          title: Text('${item['key']}'),
                          subtitle: Text('${item['value']}\n[${item['category']}]'),
                          isThreeLine: true,
                          onTap: () => _edit(existing: item),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () async {
                              await NoryxDatabase.instance.deleteMemory(id);
                              await _refresh();
                            },
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
