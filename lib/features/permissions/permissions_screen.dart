import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/services/android_bridge.dart';
import '../../core/services/permission_service.dart';

class PermissionsScreen extends StatefulWidget {
  const PermissionsScreen({super.key});
  @override
  State<PermissionsScreen> createState() => _PermissionsScreenState();
}

class _PermissionsScreenState extends State<PermissionsScreen> {
  final _service = PermissionService();
  Future<Map<String, PermissionStatus>>? _statuses;
  void _refresh() => setState(() => _statuses = _service.statuses());
  @override
  void initState() { super.initState(); _refresh(); }

  Future<void> _request(String key) async {
    switch (key) {
      case 'contacts': await _service.requestContacts(); break;
      case 'phone': await _service.requestPhone(); break;
      case 'notifications': await _service.requestNotifications(); break;
      case 'microphone': await _service.requestMicrophone(); break;
      case 'camera': await _service.requestCamera(); break;
    }
    if (mounted) _refresh();
  }

  String _label(String key) => switch (key) {
        'phone' => 'Direct phone calls (optional)',
        'camera' => 'Camera (flashlight torch only)',
        _ => key[0].toUpperCase() + key.substring(1),
      };

  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('Permission centre')), body: FutureBuilder<Map<String, PermissionStatus>>(future: _statuses, builder: (context, snapshot) {
    if (snapshot.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
    final statuses = snapshot.data ?? const {};
    return ListView(padding: const EdgeInsets.all(16), children: [
      const Text('Permissions are requested only when a feature needs them. Denying a permission leaves that feature unavailable.', style: TextStyle(height: 1.4)),
      const SizedBox(height: 14),
      ...['microphone', 'notifications', 'phone', 'contacts', 'camera'].map((key) {
        final status = statuses[key];
        return Card(child: ListTile(title: Text(_label(key)), subtitle: Text(status?.name ?? 'Unknown'), trailing: status?.isGranted == true ? const Icon(Icons.check_circle, color: Colors.green) : TextButton(onPressed: () => _request(key), child: const Text('Grant'))));
      }),
      const Padding(padding: EdgeInsets.only(top: 4, bottom: 8), child: Text('Microphone access is not requested automatically. Direct phone calls (CALL_PHONE) are optional and only used after explicit verbal or tap confirmation for your saved Quick Contacts. Camera permission is only used to toggle the flashlight torch.', style: TextStyle(fontSize: 12, height: 1.4, color: Color(0xFF525049)))),
      Card(child: ListTile(title: const Text('Accessibility service'), subtitle: const Text('Special access, managed by Android system settings'), trailing: const Icon(Icons.open_in_new), onTap: () => AndroidBridge().openAccessibilitySettings())),
      Card(child: ListTile(title: const Text('Android application settings'), subtitle: const Text('Review permissions and disable access'), trailing: const Icon(Icons.settings), onTap: () => _service.openSystemSettings())),
      const SizedBox(height: 8),
      const Text('Not requested: call logs, broad storage, SMS sending, all installed package visibility, or location.', style: TextStyle(fontSize: 12, color: Color(0xFF837E75))),
    ]);
  }));
}
