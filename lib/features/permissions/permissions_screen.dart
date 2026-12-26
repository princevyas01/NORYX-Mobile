import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/services/android_bridge.dart';
import '../../core/services/permission_service.dart';

class PermissionsScreen extends StatefulWidget {
  const PermissionsScreen({super.key});
  @override
  State<PermissionsScreen> createState() => _PermissionsScreenState();
}

class _PermissionsScreenState extends State<PermissionsScreen> with WidgetsBindingObserver {
  final _service = PermissionService();
  final _bridge = AndroidBridge();
  Map<String, PermissionStatus> _statuses = const {};
  bool _loading = true;
  bool _grantingAll = false;
  bool _ignoringBattery = false;
  bool _canFullScreen = false;
  bool _canExactAlarms = false;
  bool _accessibilityOn = false;
  bool _canDrawOverlays = false;
  bool _isDefaultAssistant = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final statuses = await _service.statuses();
    var ignoringBattery = false;
    var canFullScreen = false;
    var canExactAlarms = false;
    var accessibilityOn = false;
    var canDrawOverlays = false;
    var isDefaultAssistant = false;
    try {
      final r = await _bridge.getBackgroundReadiness();
      ignoringBattery = r.ignoringBatteryOptimizations;
      canFullScreen = r.canUseFullScreenIntent;
      canExactAlarms = r.canScheduleExactAlarms;
      accessibilityOn = r.accessibilityEnabled;
      canDrawOverlays = r.canDrawOverlays;
    } catch (_) {}
    try {
      isDefaultAssistant = await _bridge.isDefaultAssistant();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _statuses = statuses;
      _ignoringBattery = ignoringBattery;
      _canFullScreen = canFullScreen;
      _canExactAlarms = canExactAlarms;
      _accessibilityOn = accessibilityOn;
      _canDrawOverlays = canDrawOverlays;
      _isDefaultAssistant = isDefaultAssistant;
      _loading = false;
    });
  }

  Future<void> _request(String key) async {
    switch (key) {
      case 'contacts':
        await _service.requestContacts();
        break;
      case 'phone':
        await _service.requestPhone();
        break;
      case 'notifications':
        await _service.requestNotifications();
        break;
      case 'microphone':
        await _service.requestMicrophone();
        break;
      case 'camera':
        await _service.requestCamera();
        break;
    }
    if (mounted) await _refresh();
  }

  Future<void> _grantAll() async {
    if (_grantingAll) return;
    setState(() => _grantingAll = true);
    try {
      await _service.requestAllNeeded(bridge: _bridge);
      await _refresh();
    } finally {
      if (mounted) setState(() => _grantingAll = false);
    }
  }

  String _label(String key) => switch (key) {
        'phone' => 'Direct phone calls',
        'camera' => 'Camera (flashlight torch only)',
        'contacts' => 'Contacts (fallback lookup)',
        _ => key[0].toUpperCase() + key.substring(1),
      };

  @override
  Widget build(BuildContext context) {
    final specialTiles = <(String, String, bool, VoidCallback)>[
      (
        'Default digital assistant',
        _isDefaultAssistant
            ? 'Active — NORYX holds the Android assistant role for reliable background wake'
            : 'Off — tap Allow to set NORYX as your default digital assistant',
        _isDefaultAssistant,
        () => _bridge.openAssistantSettings(),
      ),
      (
        'Display over other apps (Home-screen wake)',
        _canDrawOverlays
            ? 'Allowed — Hey Jarvis can pop up over the Home screen & other apps'
            : 'Blocked — tap Allow so Hey Jarvis pops up from the Android Home Screen',
        _canDrawOverlays,
        () => _bridge.openOverlaySettings(),
      ),
      (
        'Background activity (unrestricted battery)',
        _ignoringBattery
            ? 'Allowed — ColorOS will not freeze NORYX while armed'
            : 'Restricted — tap Allow so Hey Jarvis stays alive in the background',
        _ignoringBattery,
        () => _bridge.openBatterySettings(),
      ),
      (
        'Full-screen lock-screen alerts',
        _canFullScreen
            ? 'Allowed — wake screen pops on Hey Jarvis'
            : 'Blocked — tap Allow for lock-screen wake overlay',
        _canFullScreen,
        () => _bridge.openFullScreenIntentSettings(),
      ),
      (
        'Exact alarms (reminders)',
        _canExactAlarms
            ? 'Allowed — reminders ring at exact time'
            : 'Blocked — tap Allow for on-time reminders',
        _canExactAlarms,
        () => _bridge.openExactAlarmSettings(),
      ),
      (
        'Accessibility service',
        _accessibilityOn
            ? 'Enabled — screen reading & UI agent ready'
            : 'Off — optional, enables screen reading & UI commands',
        _accessibilityOn,
        () => _bridge.openAccessibilitySettings(),
      ),
    ];

    return Scaffold(
      appBar: AppBar(title: const Text('Permission centre')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text(
                  'Grant everything NORYX needs for hands-free background listening, lock-screen wake, direct calling, flashlight, and reminders.',
                  style: TextStyle(height: 1.4),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _grantingAll ? null : _grantAll,
                  icon: const Icon(Icons.verified_user_outlined),
                  label: Text(_grantingAll ? 'Requesting permissions…' : 'Grant all permissions'),
                ),
                const SizedBox(height: 14),
                ...['microphone', 'notifications', 'phone', 'camera', 'contacts'].map((key) {
                  final status = _statuses[key];
                  final granted = status?.isGranted == true;
                  return Card(
                    child: ListTile(
                      title: Text(_label(key)),
                      subtitle: Text(status?.name ?? 'Unknown'),
                      trailing: granted
                          ? const Icon(Icons.check_circle, color: Colors.green)
                          : TextButton(onPressed: () => _request(key), child: const Text('Grant')),
                    ),
                  );
                }),
                const SizedBox(height: 8),
                ...specialTiles.map(
                  (t) => Card(
                    child: ListTile(
                      title: Text(t.$1),
                      subtitle: Text(t.$2, style: const TextStyle(fontSize: 12)),
                      trailing: t.$3
                          ? const Icon(Icons.check_circle, color: Colors.green)
                          : TextButton(onPressed: t.$4, child: const Text('Allow')),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  child: ListTile(
                    title: const Text('Android application settings'),
                    subtitle: const Text('Review permissions, Auto-launch, and disable access'),
                    trailing: const Icon(Icons.settings),
                    onTap: () => _service.openSystemSettings(),
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Not requested: call logs, broad storage, SMS sending, or location.',
                  style: TextStyle(fontSize: 12, color: Color(0xFF837E75)),
                ),
              ],
            ),
    );
  }
}
