import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/services/permission_service.dart';
import '../../core/services/reminder_service.dart';

class RemindersScreen extends StatefulWidget {
  const RemindersScreen({super.key});
  @override
  State<RemindersScreen> createState() => _RemindersScreenState();
}

class _RemindersScreenState extends State<RemindersScreen> {
  Future<List<Map<String, Object?>>>? _items;
  void _refresh() => setState(() => _items = ReminderService().list());
  @override
  void initState() { super.initState(); _refresh(); }

  Future<void> _create() async {
    final title = TextEditingController();
    final body = TextEditingController();
    var when = DateTime.now().add(const Duration(hours: 1));
    final yes = await showDialog<bool>(context: context, builder: (context) => StatefulBuilder(builder: (context, setDialog) => AlertDialog(
      title: const Text('New reminder'),
      content: SizedBox(width: 420, child: Column(mainAxisSize: MainAxisSize.min, children: [TextField(controller: title, decoration: const InputDecoration(labelText: 'Reminder')), TextField(controller: body, decoration: const InputDecoration(labelText: 'Details')), const SizedBox(height: 10), OutlinedButton.icon(onPressed: () async { final selected = await showDatePicker(context: context, firstDate: DateTime.now(), lastDate: DateTime.now().add(const Duration(days: 3650)), initialDate: when); if (selected != null) setDialog(() => when = DateTime(selected.year, selected.month, selected.day, when.hour, when.minute)); }, icon: const Icon(Icons.calendar_month), label: Text('${when.year}-${when.month.toString().padLeft(2, '0')}-${when.day.toString().padLeft(2, '0')}')), OutlinedButton.icon(onPressed: () async { final selected = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(when)); if (selected != null) setDialog(() => when = DateTime(when.year, when.month, when.day, selected.hour, selected.minute)); }, icon: const Icon(Icons.schedule), label: Text(TimeOfDay.fromDateTime(when).format(context)))])),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Schedule'))],
    )));
    if (yes == true) {
      final status = await PermissionService().requestNotifications();
      if (!status.isGranted) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Notification permission is required. Reminder was not scheduled.')));
        title.dispose(); body.dispose();
        return;
      }
      try {
        await ReminderService().create(title: title.text, body: body.text, fireAt: when);
        if (mounted) _refresh();
      } catch (error) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Reminder failed: $error')));
      }
    }
    title.dispose(); body.dispose();
  }

  Future<void> _cancel(String id) async { await ReminderService().cancel(id); if (mounted) _refresh(); }

  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('Reminders')), body: FutureBuilder<List<Map<String, Object?>>>(future: _items, builder: (context, snapshot) {
    if (snapshot.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
    if (snapshot.hasError) return Center(child: Text('${snapshot.error}'));
    final rows = snapshot.data ?? const [];
    if (rows.isEmpty) return const Center(child: Text('No reminders scheduled.'));
    return ListView.separated(padding: const EdgeInsets.all(14), itemCount: rows.length, separatorBuilder: (_, __) => const SizedBox(height: 8), itemBuilder: (context, i) {
      final row = rows[i];
      final id = row['id'] as String;
      final at = DateTime.fromMillisecondsSinceEpoch(row['fire_at'] as int).toLocal();
      final status = row['status'] as String? ?? 'scheduled';
      final stateLabel = switch (status) {
        'fired' => 'Triggered',
        'missed' => 'Missed while the device was off',
        'cancelled' => 'Cancelled',
        'blocked' => 'Notifications disabled by Android',
        _ => 'Scheduled',
      };
      final stateIcon = switch (status) {
        'fired' => Icons.notifications_active,
        'missed' => Icons.notifications_paused,
        'cancelled' => Icons.notifications_off,
        'blocked' => Icons.notification_important_outlined,
        _ => Icons.schedule,
      };
      return Card(
        child: ListTile(
          title: Text('${row['title']}'),
          subtitle: Text('${at.toString()}\n$stateLabel\n${row['body']}'),
          isThreeLine: true,
          leading: Icon(stateIcon),
          trailing: status == 'scheduled'
              ? IconButton(
                  onPressed: () => _cancel(id),
                  icon: const Icon(Icons.cancel_outlined),
                  tooltip: 'Cancel reminder',
                )
              : null,
        ),
      );
    });
  }), floatingActionButton: FloatingActionButton.extended(onPressed: _create, icon: const Icon(Icons.add_alert), label: const Text('Add reminder')));
}
