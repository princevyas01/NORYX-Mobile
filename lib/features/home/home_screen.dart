import 'package:flutter/material.dart';

import '../../core/models/noryx_state.dart';
import '../chat/chat_screen.dart';
import '../models/models_screen.dart';
import '../permissions/permissions_screen.dart';
import '../../core/services/android_bridge.dart';
import '../../core/theme/noryx_theme.dart';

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

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.fromLTRB(20, 18, 20, 28), children: [
        Row(children: [
          Container(width: 44, height: 44, decoration: BoxDecoration(color: NoryxTheme.surfaceAlt, borderRadius: BorderRadius.circular(14), border: Border.all(color: NoryxTheme.cyan.withValues(alpha: .35))), child: const Icon(Icons.hub_rounded, color: NoryxTheme.cyan)),
          const SizedBox(width: 12),
          const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('NORYX', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 2.4, fontSize: 21)), Text('MOBILE OPERATING AGENT', style: TextStyle(color: NoryxTheme.muted, fontSize: 10, letterSpacing: 1.4))])),
          const _StatusPill(label: 'STOPPED', color: NoryxTheme.muted),
        ]),
        const SizedBox(height: 26),
        Container(padding: const EdgeInsets.all(20), decoration: BoxDecoration(gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF122638), Color(0xFF0B121D)]), borderRadius: BorderRadius.circular(24), border: Border.all(color: NoryxTheme.cyan.withValues(alpha: .18))), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('SYSTEM STATUS', style: TextStyle(color: NoryxTheme.cyan, fontSize: 10, letterSpacing: 1.8, fontWeight: FontWeight.w700)),
          const SizedBox(height: 14),
          const Text('Local controls ready.', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text('Voice activation remains disabled until wake-word and owner-verification models are installed and the runtime is validated.', style: TextStyle(color: Colors.white.withValues(alpha: .68), height: 1.45)),
          const SizedBox(height: 18),
          const Wrap(spacing: 8, runSpacing: 8, children: [
            _StatusPill(label: 'MICROPHONE OFF', color: Color(0xFF83A3B8)),
            _StatusPill(label: 'LOCAL FIRST', color: NoryxTheme.cyan),
            _StatusPill(label: 'CLOUD CONSENT ONLY', color: Color(0xFF83A3B8)),
          ]),
          const SizedBox(height: 14),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.tonalIcon(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PermissionsScreen())),
              icon: const Icon(Icons.mic_outlined, size: 18),
              label: const Text('Permissions'),
            ),
            FilledButton.tonalIcon(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ModelsScreen())),
              icon: const Icon(Icons.download_outlined, size: 18),
              label: const Text('Models'),
            ),
          ]),
        ])),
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
