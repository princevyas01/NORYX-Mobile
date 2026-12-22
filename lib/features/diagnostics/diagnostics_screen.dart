import 'package:flutter/material.dart';

import '../../core/services/runtime_journal.dart';
import '../../core/theme/noryx_theme.dart';

class DiagnosticsScreen extends StatefulWidget {
  const DiagnosticsScreen({super.key});
  @override
  State<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends State<DiagnosticsScreen> {
  String _log = 'Loading diagnostics…';
  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    final value = await RuntimeJournal.instance.readRecent();
    if (mounted) setState(() => _log = value.isEmpty ? 'No runtime events.' : value);
  }

  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('Diagnostics'), actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))]), body: ListView(padding: const EdgeInsets.all(16), children: [
    const Card(child: Padding(padding: EdgeInsets.all(15), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('CAPABILITY STATE', style: TextStyle(color: NoryxTheme.cyan, fontWeight: FontWeight.w700, letterSpacing: 1.2)), SizedBox(height: 12), _StateLine('Notes / SQLite', 'Available (v3 w/ Quick Contacts)'), _StateLine('Reminders / AlarmManager', 'Implemented, device test pending'), _StateLine('App launch / SpinWave', 'Allowlisted + external play intent'), _StateLine('Calls', 'Quick Contacts + verbal/tap confirm + ACTION_CALL/DIAL'), _StateLine('Wake word / ASR / TTS', 'Zipformer2 KWS + Whisper + Kokoro/Piper + offline device TTS'), _StateLine('Owner verification', 'WeSpeaker/3D-Speaker ONNX + Keystore AES-256-GCM'), _StateLine('Local GGUF', 'CPU llama.cpp runtime (on demand)'), _StateLine('Gmail', 'M015 OAuth wired'), _StateLine('Gemini', 'Optional, explicit per-task consent')]))) ,
    const SizedBox(height: 12),
    const Text('LOCAL EVENT JOURNAL', style: TextStyle(color: NoryxTheme.muted, fontSize: 11, letterSpacing: 1.3, fontWeight: FontWeight.w700)),
    const SizedBox(height: 8),
    Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: NoryxTheme.surface, borderRadius: BorderRadius.circular(14)), child: SelectableText(_log, style: const TextStyle(fontFamily: 'monospace', fontSize: 11, height: 1.45))),
  ]));
}

class _StateLine extends StatelessWidget {
  const _StateLine(this.label, this.value);
  final String label, value;
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.only(bottom: 7), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: Text(label)), const SizedBox(width: 12), Flexible(child: Text(value, textAlign: TextAlign.end, style: const TextStyle(color: NoryxTheme.muted)))]));
}
