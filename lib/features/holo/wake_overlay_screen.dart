import 'package:flutter/material.dart';

import '../../core/services/noryx_tts_service.dart';
import '../../core/services/noryx_voice_assistant_service.dart';
import '../../core/theme/noryx_theme.dart';
import 'noryx_holo_controller.dart';
import 'noryx_holo_entity.dart';

/// Full-screen lock-screen wake overlay displaying the exact j2.0 golden
/// holographic particle entity over a pure obsidian canvas.
class WakeOverlayScreen extends StatelessWidget {
  const WakeOverlayScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final voice = NoryxVoiceAssistantService.instance;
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
              ValueListenableBuilder<AssistantHoloState>(
                valueListenable: voice.holoState,
                builder: (_, st, _) => ValueListenableBuilder<double>(
                  valueListenable: voice.audioEnergy,
                  builder: (_, energy, _) => NoryxHoloEntity(
                    size: 290,
                    state: st,
                    audioEnergy: energy,
                  ),
                ),
              ),
              const SizedBox(height: 24),
              ValueListenableBuilder<String>(
                valueListenable: voice.statusText,
                builder: (_, status, _) => Text(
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
                        style: const TextStyle(color: NoryxTheme.cyan, fontSize: 13, height: 1.4),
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
                    onPressed: () => voice.triggerManualWakeTurn(),
                    icon: const Icon(Icons.mic),
                    label: const Text('Speak again'),
                  ),
                  OutlinedButton.icon(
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
