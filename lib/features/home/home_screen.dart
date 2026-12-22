import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/models/noryx_state.dart';
import '../../core/services/android_bridge.dart';
import '../../core/services/noryx_voice_assistant_service.dart';
import '../../core/theme/noryx_theme.dart';
import '../chat/chat_screen.dart';
import '../holo/noryx_holo_controller.dart';
import '../holo/noryx_holo_entity.dart';
import '../holo/wake_overlay_screen.dart';
import '../models/models_screen.dart';
import '../permissions/permissions_screen.dart';
import '../security/security_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  DeviceSnapshot? _device;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final value = await AndroidBridge().getDeviceInfo();
      if (mounted) setState(() { _device = value; _error = null; _loading = false; });
    } catch (error) {
      if (mounted) setState(() { _error = '$error'; _loading = false; });
    }
  }

  String _size(int bytes) => bytes <= 0 ? 'Unknown' : '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';

  Future<void> _toggleHeyNoryx() async {
    final voice = NoryxVoiceAssistantService.instance;
    if (voice.isArmed.value) {
      await voice.stop();
      return;
    }
    var mic = await Permission.microphone.status;
    if (!mic.isGranted) mic = await Permission.microphone.request();
    var notif = await Permission.notification.status;
    if (!notif.isGranted) notif = await Permission.notification.request();
    if (!mic.isGranted || !notif.isGranted) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Grant Microphone and Notifications first to arm Hey NORYX.')),
        );
      }
      return;
    }
    try {
      await voice.armWakeAssistant();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$error')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final voice = NoryxVoiceAssistantService.instance;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.fromLTRB(20, 18, 20, 28), children: [
        Row(children: [
          Container(width: 44, height: 44, decoration: BoxDecoration(color: NoryxTheme.surfaceAlt, borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFFF5B84B).withValues(alpha: .35))), child: const Icon(Icons.hub_rounded, color: Color(0xFFF5B84B))),
          const SizedBox(width: 12),
          const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('NORYX', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 2.4, fontSize: 21)), Text('MOBILE OPERATING AGENT', style: TextStyle(color: NoryxTheme.muted, fontSize: 10, letterSpacing: 1.4))])),
          ValueListenableBuilder<bool>(
            valueListenable: voice.isArmed,
            builder: (_, armed, _) => _StatusPill(
              label: armed ? 'ARMED' : 'STOPPED',
              color: armed ? const Color(0xFFF5B84B) : NoryxTheme.muted,
            ),
          ),
        ]),
        const SizedBox(height: 18),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF0A0908), Color(0xFF050609)],
            ),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: const Color(0xFFF5B84B).withValues(alpha: .22)),
          ),
          child: Column(
            children: [
              GestureDetector(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const WakeOverlayScreen()),
                ),
                child: ValueListenableBuilder<AssistantHoloState>(
                  valueListenable: voice.holoState,
                  builder: (_, st, _) => ValueListenableBuilder<double>(
                    valueListenable: voice.audioEnergy,
                    builder: (_, energy, _) => NoryxHoloEntity(
                      size: 210,
                      state: st,
                      audioEnergy: energy,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              ValueListenableBuilder<String>(
                valueListenable: voice.statusText,
                builder: (_, txt, _) => Text(
                  txt,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Color(0xFFFFD88A), fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  ValueListenableBuilder<bool>(
                    valueListenable: voice.isArmed,
                    builder: (_, armed, _) => FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: armed ? Colors.redAccent : const Color(0xFFF5B84B),
                        foregroundColor: Colors.black,
                      ),
                      onPressed: _toggleHeyNoryx,
                      icon: Icon(armed ? Icons.stop_circle_outlined : Icons.mic, size: 18),
                      label: Text(armed ? 'Stop Hey NORYX' : 'Arm Hey NORYX'),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const SecurityScreen()),
                    ),
                    icon: const Icon(Icons.record_voice_over_outlined, size: 18),
                    label: const Text('Enroll Voice'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PermissionsScreen())),
                    icon: const Icon(Icons.shield_outlined, size: 18),
                    label: const Text('Permissions'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ModelsScreen())),
                    icon: const Icon(Icons.download_outlined, size: 18),
                    label: const Text('Models'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const Text('DEVICE TELEMETRY', style: TextStyle(fontSize: 11, color: NoryxTheme.muted, fontWeight: FontWeight.w700, letterSpacing: 1.5)),
        const SizedBox(height: 10),
        if (_loading) const LinearProgressIndicator(minHeight: 2),
        if (_error != null) Card(child: Padding(padding: const EdgeInsets.all(16), child: Text('Native device bridge unavailable: $_error'))),
        if (_device != null) Wrap(spacing: 10, runSpacing: 10, children: [
          _MetricCard(label: 'DEVICE', value: '${_device!.manufacturer} ${_device!.model}', icon: Icons.phone_android),
          _MetricCard(label: 'ANDROID', value: '${_device!.androidVersion} / API ${_device!.apiLevel}', icon: Icons.android),
          _MetricCard(label: 'SOC', value: _device!.socModel, icon: Icons.memory),
          _MetricCard(label: 'CPU CORES', value: '${_device!.cpuCores}', icon: Icons.developer_board),
          _MetricCard(label: 'BATTERY', value: _device!.batteryPercent < 0 ? 'Unavailable' : '${_device!.batteryPercent}%', icon: Icons.battery_std),
          _MetricCard(label: 'TOTAL RAM', value: _size(_device!.totalRamBytes), icon: Icons.memory),
          _MetricCard(label: 'AVAILABLE RAM', value: _size(_device!.availableRamBytes), icon: Icons.memory_outlined),
          _MetricCard(label: 'FREE STORAGE', value: _size(_device!.freeStorageBytes), icon: Icons.storage),
        ]),
        const SizedBox(height: 20),
        const Text('QUICK COMMANDS', style: TextStyle(fontSize: 11, color: NoryxTheme.muted, fontWeight: FontWeight.w700, letterSpacing: 1.5)),
        const SizedBox(height: 10),
        const Wrap(spacing: 8, runSpacing: 8, children: [
          _CommandChip('Open WhatsApp'), _CommandChip('Open YouTube'), _CommandChip('Check battery'), _CommandChip('Read the screen'),
        ]),
      ]),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.color});
  final String label;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6), decoration: BoxDecoration(color: color.withValues(alpha: .10), borderRadius: BorderRadius.circular(20), border: Border.all(color: color.withValues(alpha: .28))), child: Text(label, style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: .8)));
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({required this.label, required this.value, required this.icon});
  final String label, value;
  final IconData icon;
  @override
  Widget build(BuildContext context) => SizedBox(width: (MediaQuery.sizeOf(context).width - 50) / 2, child: Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Icon(icon, color: NoryxTheme.cyan, size: 18), const SizedBox(height: 12), Text(label, style: const TextStyle(fontSize: 9, color: NoryxTheme.muted, letterSpacing: 1)), const SizedBox(height: 5), Text(value, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13), maxLines: 2, overflow: TextOverflow.ellipsis)]))));
}

class _CommandChip extends StatelessWidget {
  const _CommandChip(this.label);
  final String label;
  @override
  Widget build(BuildContext context) => ActionChip(avatar: const Icon(Icons.bolt, size: 15, color: NoryxTheme.cyan), label: Text(label), onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ChatScreen(initialCommand: label))));
}
