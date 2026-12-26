import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/services/android_bridge.dart';
import '../../core/services/noryx_tts_service.dart';
import '../../core/services/noryx_voice_assistant_service.dart';
import '../../core/theme/noryx_theme.dart';
import 'noryx_holo_entity.dart';

/// Full-screen lock-screen wake overlay displaying the exact j2.0 golden
/// holographic particle entity over a pure obsidian canvas.
class WakeOverlayScreen extends StatefulWidget {
  const WakeOverlayScreen({super.key});

  @override
  State<WakeOverlayScreen> createState() => _WakeOverlayScreenState();
}

class _WakeOverlayScreenState extends State<WakeOverlayScreen> {
  final _voice = NoryxVoiceAssistantService.instance;

  @override
  void initState() {
    super.initState();
    _voice.overlayOpen.value = true;
    unawaited(AndroidBridge().logVoiceDiag('overlay shown'));
  }

  @override
  void dispose() {
    _voice.overlayOpen.value = false;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final voice = _voice;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          child: Column(
            children: [
              Row(
                children: [
                  const Text(
                    'NORYX',
                    style: TextStyle(
                      color: Color(0xFFF5B84B),
                      letterSpacing: 3.2,
                      fontWeight: FontWeight.w800,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(width: 10),
                  ValueListenableBuilder<String>(
                    valueListenable: NoryxTtsService.instance.activeEngineLabel,
                    builder: (_, label, _) => Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.white10,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        label,
                        style: const TextStyle(color: Colors.white70, fontSize: 10),
                      ),
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Dismiss overlay',
                    onPressed: () async {
                      await voice.dismissOverlay();
                      if (context.mounted) Navigator.of(context).pop();
                    },
                    icon: const Icon(Icons.close, color: Colors.white70),
                  ),
                ],
              ),
              const Spacer(),
              NoryxHoloEntity(
                size: 290,
                stateListenable: voice.holoState,
                energyListenable: voice.audioEnergy,
              ),
              const SizedBox(height: 24),
              ValueListenableBuilder<String>(
                valueListenable: voice.lastReply,
                builder: (_, reply, _) => ValueListenableBuilder<String>(
                  valueListenable: voice.statusText,
                  builder: (_, status, _) => (status.isEmpty || (reply.isNotEmpty && reply == status))
                      ? const SizedBox.shrink()
                      : Text(
                          status,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Color(0xFFFFD88A),
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            height: 1.4,
                          ),
                        ),
                ),
              ),
              const SizedBox(height: 12),
              ValueListenableBuilder<String>(
                valueListenable: voice.lastTranscript,
                builder: (_, transcript, _) => transcript.isEmpty
                    ? const SizedBox.shrink()
                    : Text(
                        '“$transcript”',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white70, fontSize: 13),
                      ),
              ),
              const SizedBox(height: 8),
              ValueListenableBuilder<String>(
                valueListenable: voice.lastReply,
                builder: (_, reply, _) => reply.isEmpty
                    ? const SizedBox.shrink()
                    : Text(
                        reply,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: NoryxTheme.solarGold, fontSize: 13, height: 1.4),
                      ),
              ),
              ValueListenableBuilder<String>(
                valueListenable: voice.lastPerfSummary,
                builder: (_, perf, _) => perf.isEmpty
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          perf,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 10,
                            letterSpacing: 0.2,
                          ),
                        ),
                      ),
              ),
              ValueListenableBuilder<PendingVoiceCall?>(
                valueListenable: voice.pendingCall,
                builder: (_, call, _) {
                  if (call == null) return const SizedBox.shrink();
                  return Container(
                    margin: const EdgeInsets.only(top: 14),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1A1407),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: const Color(0xFFF5B84B).withValues(alpha: 0.55)),
                    ),
                    child: Column(
                      children: [
                        Text(
                          call.directCallEligible
                              ? 'Call ${call.selected.name} (${call.selected.number})?'
                              : 'Open dialer for ${call.selected.name} (${call.selected.number})?',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 14),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                side: const BorderSide(color: Colors.white30),
                              ),
                              onPressed: () => voice.resolvePendingCall(confirmed: false),
                              child: const Text('Cancel'),
                            ),
                            const SizedBox(width: 12),
                            FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.greenAccent,
                                foregroundColor: Colors.black,
                              ),
                              onPressed: () => voice.resolvePendingCall(confirmed: true),
                              icon: const Icon(Icons.call, size: 18),
                              label: Text(call.directCallEligible ? 'Call now' : 'Open dialer'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
              const Spacer(),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      backgroundColor: NoryxTheme.solarGold,
                      foregroundColor: NoryxTheme.ink,
                    ),
                    onPressed: () => voice.triggerManualWakeTurn(),
                    icon: const Icon(Icons.mic),
                    label: const Text('Speak again'),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.redAccent,
                      side: const BorderSide(color: Colors.redAccent),
                    ),
                    onPressed: () async {
                      await voice.stop();
                      if (context.mounted) Navigator.of(context).pop();
                    },
                    icon: const Icon(Icons.stop_circle_outlined, color: Colors.redAccent),
                    label: const Text('Stop listening', style: TextStyle(color: Colors.redAccent)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
