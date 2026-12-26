import 'dart:async';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/models/noryx_state.dart';
import '../../core/services/android_bridge.dart';
import '../../core/services/noryx_voice_assistant_service.dart';
import '../../core/services/permission_service.dart';
import '../../core/theme/noryx_theme.dart';
import '../chat/chat_screen.dart';
import '../contacts/saved_contacts_screen.dart';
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

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  DeviceSnapshot? _device;
  String? _error;
  bool _loading = true;
  bool _canFullScreen = true;
  bool _ignoringBattery = true;
  bool _canExactAlarms = true;
  bool _accessibilityOn = true;
  bool _canDrawOverlays = true;
  bool _hasMissingRuntimePerms = false;
  bool _requestingAllPerms = false;
  bool _promptedBgOnArm = false;
  Timer? _micDiagTimer;
  final ValueNotifier<VoiceDiagCounters?> _nativeDiag =
      ValueNotifier<VoiceDiagCounters?>(null);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    _checkBackgroundReadiness();
    unawaited(_pollMicDiag());
    _micDiagTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      unawaited(_pollMicDiag());
    });
  }

  @override
  void dispose() {
    _micDiagTimer?.cancel();
    _nativeDiag.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _pollMicDiag() async {
    final counters = await AndroidBridge().getVoiceDiagCounters();
    if (!mounted) return;
    _nativeDiag.value = counters;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkBackgroundReadiness();
    }
  }

  Future<void> _checkBackgroundReadiness() async {
    try {
      final r = await AndroidBridge().getBackgroundReadiness();
      final st = await PermissionService().statuses();
      final missingRuntime = st.values.any((s) => !s.isGranted);
      if (mounted) {
        setState(() {
          _canFullScreen = r.canUseFullScreenIntent;
          _ignoringBattery = r.ignoringBatteryOptimizations;
          _canExactAlarms = r.canScheduleExactAlarms;
          _accessibilityOn = r.accessibilityEnabled;
          _canDrawOverlays = r.canDrawOverlays;
          _hasMissingRuntimePerms = missingRuntime;
        });
      }
    } catch (_) {}
  }

  Future<void> _grantAllPermissions() async {
    if (_requestingAllPerms) return;
    setState(() => _requestingAllPerms = true);
    try {
      await PermissionService().requestAllNeeded();
      await _checkBackgroundReadiness();
    } finally {
      if (mounted) setState(() => _requestingAllPerms = false);
    }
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
      if (!_ignoringBattery && !_promptedBgOnArm) {
        _promptedBgOnArm = true;
        try {
          await AndroidBridge().openBatterySettings();
        } catch (_) {}
      }
    } catch (error) {
      if (mounted) {
        final msg = '$error';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(msg),
            action: msg.toLowerCase().contains('model manager')
                ? SnackBarAction(
                    label: 'Models',
                    textColor: NoryxTheme.solarGold,
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const ModelsScreen()),
                    ),
                  )
                : null,
          ),
        );
      }
    }
  }

  Future<void> _speakNowInline() async {
    final res = await NoryxVoiceAssistantService.instance.captureAndRunChatVoiceTurn();
    if (mounted && res.transcript.isEmpty && res.reply == 'Already processing a voice turn.') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Still finishing the previous voice turn…')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final voice = NoryxVoiceAssistantService.instance;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.fromLTRB(20, 18, 20, 28), children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: NoryxTheme.surface,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: NoryxTheme.hairline),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircleAvatar(radius: 4, backgroundColor: NoryxTheme.solarGold),
                SizedBox(width: 7),
                Text(
                  'NORYX · LOCAL',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 1.1, color: NoryxTheme.ink),
                ),
              ],
            ),
          ),
          const Spacer(),
          ValueListenableBuilder<bool>(
            valueListenable: voice.isArmed,
            builder: (_, armed, _) => _StatusPill(
              label: armed ? 'LISTENING' : 'STOPPED',
              color: armed ? NoryxTheme.goldInk : NoryxTheme.inkSecondary,
              bgColor: armed ? NoryxTheme.solarSoft : NoryxTheme.surfaceAlt,
            ),
          ),
        ]),
        const SizedBox(height: 18),
        const Text(
          'Assistant',
          style: TextStyle(fontSize: 32, fontWeight: FontWeight.w700, letterSpacing: -0.9, color: NoryxTheme.ink),
        ),
        const SizedBox(height: 2),
        const Text(
          'Private on-device voice & operating agent',
          style: TextStyle(color: NoryxTheme.inkSecondary, fontSize: 13),
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.fromLTRB(18, 22, 18, 18),
          decoration: BoxDecoration(
            color: const Color(0xFF0A0A0C),
            borderRadius: BorderRadius.circular(26),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.14),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Column(
            children: [
              GestureDetector(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const WakeOverlayScreen()),
                ),
                child: NoryxHoloEntity(
                  size: 224,
                  stateListenable: voice.holoState,
                  energyListenable: voice.audioEnergy,
                ),
              ),
              const SizedBox(height: 10),
              ValueListenableBuilder<String>(
                valueListenable: voice.statusText,
                builder: (_, txt, _) => Text(
                  txt,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Color(0xFFF6D97C), fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(height: 12),
              ValueListenableBuilder<String>(
                valueListenable: voice.lastTranscript,
                builder: (_, transcript, _) => transcript.isEmpty
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          '“$transcript”',
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white70, fontSize: 12),
                        ),
                      ),
              ),
              ValueListenableBuilder<String>(
                valueListenable: voice.lastReply,
                builder: (_, reply, _) => reply.isEmpty
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          reply,
                          textAlign: TextAlign.center,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: NoryxTheme.solarGold, fontSize: 12, height: 1.35),
                        ),
                      ),
              ),
              ValueListenableBuilder<String>(
                valueListenable: voice.lastPerfSummary,
                builder: (_, perf, _) => perf.isEmpty
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          perf,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white54, fontSize: 10),
                        ),
                      ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  ValueListenableBuilder<bool>(
                    valueListenable: voice.isArmed,
                    builder: (_, armed, _) => FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: armed ? NoryxTheme.danger : NoryxTheme.solarGold,
                        foregroundColor: armed ? Colors.white : NoryxTheme.ink,
                      ),
                      onPressed: _toggleHeyNoryx,
                      icon: Icon(armed ? Icons.stop_circle_outlined : Icons.mic, size: 18),
                      label: Text(armed ? 'Stop Hey NORYX' : 'Arm Hey NORYX'),
                    ),
                  ),
                  ValueListenableBuilder<bool>(
                    valueListenable: voice.isCapturingPtt,
                    builder: (_, capturing, _) => FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        backgroundColor: capturing ? NoryxTheme.solarSoft : Colors.white12,
                        foregroundColor: capturing ? NoryxTheme.ink : NoryxTheme.solarGold,
                        side: const BorderSide(color: Colors.white24),
                      ),
                      onPressed: capturing ? null : _speakNowInline,
                      icon: Icon(capturing ? Icons.hearing : Icons.record_voice_over, size: 18),
                      label: Text(capturing ? 'Listening…' : 'Speak now'),
                    ),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white24),
                    ),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const SecurityScreen()),
                    ),
                    icon: const Icon(Icons.shield_outlined, size: 18),
                    label: const Text('Enroll Voice'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (!_canFullScreen ||
            !_ignoringBattery ||
            !_canExactAlarms ||
            !_canDrawOverlays ||
            _hasMissingRuntimePerms ||
            !_accessibilityOn)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: NoryxTheme.solarSoft,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: NoryxTheme.solarGold.withValues(alpha: 0.6)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Permissions needed for Home-screen & lock-screen wake',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: NoryxTheme.ink),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Enable Display over other apps so "Hey NORYX" pops up on your Android Home Screen without opening the app manually, plus Battery & runtime permissions.',
                  style: TextStyle(fontSize: 11, color: NoryxTheme.inkSecondary, height: 1.3),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (_hasMissingRuntimePerms || !_canDrawOverlays || !_ignoringBattery)
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: NoryxTheme.ink,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: _requestingAllPerms ? null : _grantAllPermissions,
                        icon: const Icon(Icons.verified_user_outlined, size: 16),
                        label: Text(
                          _requestingAllPerms ? 'Asking…' : 'Grant all permissions',
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                    if (!_canDrawOverlays)
                      FilledButton.tonalIcon(
                        onPressed: () => AndroidBridge().openOverlaySettings(),
                        icon: const Icon(Icons.layers_outlined, size: 16),
                        label: const Text('Display over other apps', style: TextStyle(fontSize: 11)),
                      ),
                    if (!_ignoringBattery)
                      FilledButton.tonalIcon(
                        onPressed: () => AndroidBridge().openBatterySettings(),
                        icon: const Icon(Icons.battery_saver, size: 16),
                        label: const Text('Allow Background Activity', style: TextStyle(fontSize: 11)),
                      ),
                    if (!_canFullScreen)
                      FilledButton.tonalIcon(
                        onPressed: () => AndroidBridge().openFullScreenIntentSettings(),
                        icon: const Icon(Icons.fullscreen, size: 16),
                        label: const Text('Full-Screen Alerts', style: TextStyle(fontSize: 11)),
                      ),
                    if (!_canExactAlarms)
                      FilledButton.tonalIcon(
                        onPressed: () => AndroidBridge().openExactAlarmSettings(),
                        icon: const Icon(Icons.alarm, size: 16),
                        label: const Text('Exact Alarms', style: TextStyle(fontSize: 11)),
                      ),
                    if (!_accessibilityOn)
                      FilledButton.tonalIcon(
                        onPressed: () => AndroidBridge().openAccessibilitySettings(),
                        icon: const Icon(Icons.accessibility_new, size: 16),
                        label: const Text('Accessibility', style: TextStyle(fontSize: 11)),
                      ),
                  ],
                ),
              ],
            ),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                backgroundColor: NoryxTheme.surface,
                foregroundColor: NoryxTheme.ink,
                side: const BorderSide(color: NoryxTheme.hairline),
              ),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SavedContactsScreen())),
              icon: const Icon(Icons.contacts_outlined, size: 17),
              label: const Text('Quick Contacts'),
            ),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                backgroundColor: NoryxTheme.surface,
                foregroundColor: NoryxTheme.ink,
                side: const BorderSide(color: NoryxTheme.hairline),
              ),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PermissionsScreen())),
              icon: const Icon(Icons.shield_outlined, size: 17),
              label: const Text('Permissions'),
            ),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                backgroundColor: NoryxTheme.surface,
                foregroundColor: NoryxTheme.ink,
                side: const BorderSide(color: NoryxTheme.hairline),
              ),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ModelsScreen())),
              icon: const Icon(Icons.download_outlined, size: 17),
              label: const Text('Models'),
            ),
          ],
        ),
        const SizedBox(height: 24),
        const Text('MIC STATUS', style: TextStyle(fontSize: 11, color: NoryxTheme.muted, fontWeight: FontWeight.w700, letterSpacing: 1.5)),
        const SizedBox(height: 10),
        _MicStatusCard(
          nativeDiag: _nativeDiag,
          dartDiag: voice.diagSnapshot,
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
  const _StatusPill({required this.label, required this.color, required this.bgColor});
  final String label;
  final Color color;
  final Color bgColor;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: NoryxTheme.hairline),
        ),
        child: Text(label, style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.w700, letterSpacing: .6)),
      );
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({required this.label, required this.value, required this.icon});
  final String label, value;
  final IconData icon;
  @override
  Widget build(BuildContext context) => SizedBox(width: (MediaQuery.sizeOf(context).width - 50) / 2, child: Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Icon(icon, color: NoryxTheme.cyan, size: 18), const SizedBox(height: 12), Text(label, style: const TextStyle(fontSize: 9, color: NoryxTheme.muted, letterSpacing: 1)), const SizedBox(height: 5), Text(value, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13), maxLines: 2, overflow: TextOverflow.ellipsis)]))));
}

class _MicStatusCard extends StatelessWidget {
  const _MicStatusCard({required this.nativeDiag, required this.dartDiag});
  final ValueNotifier<VoiceDiagCounters?> nativeDiag;
  final ValueNotifier<VoiceDiagSnapshot> dartDiag;

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: ValueListenableBuilder<VoiceDiagCounters?>(
            valueListenable: nativeDiag,
            builder: (_, n, _) => ValueListenableBuilder<VoiceDiagSnapshot>(
              valueListenable: dartDiag,
              builder: (_, d, _) {
                final lines = <String>[
                  if (n == null)
                    'Native: unavailable'
                  else ...[
                    'Native: frames=${n.framesRead} rms=${n.rms.toStringAsFixed(4)} peak=${n.peak.toStringAsFixed(4)} zero=${n.zeroFrames}',
                    'Source: ${n.audioSource} · silenced=${n.isClientSilenced ?? "n/a"} · resumed=${n.activityResumed}',
                    'Drops: overflow=${n.overflowCount} noSink=${n.droppedNoSink}',
                  ],
                  'Dart: recv=${d.framesReceived} fed=${d.framesFedToKws} dropBusy=${d.framesDroppedBusy} proc=${d.framesProcessedByKws} hits=${d.wakeHits}',
                  'State: lifecycle=${d.lifecycleState} armed=${d.armed} cmd=${d.capturingCmd} turn=${d.processingTurn}',
                ];
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final line in lines)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: Text(
                          line,
                          style: const TextStyle(
                            fontSize: 11,
                            fontFamily: 'monospace',
                            color: NoryxTheme.inkSecondary,
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      );
}

class _CommandChip extends StatelessWidget {
  const _CommandChip(this.label);
  final String label;
  @override
  Widget build(BuildContext context) => ActionChip(avatar: const Icon(Icons.bolt, size: 15, color: NoryxTheme.cyan), label: Text(label), onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ChatScreen(initialCommand: label))));
}
