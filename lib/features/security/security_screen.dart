import 'dart:async';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/bridges/noryx_speaker_bridge.dart';
import '../../core/navigation/noryx_route_observer.dart';
import '../../core/services/android_bridge.dart';
import '../../core/services/noryx_voice_assistant_service.dart';
import '../../core/services/owner_voice_service.dart';
import '../../core/services/voice_service.dart';
import '../../core/theme/noryx_theme.dart';
import '../holo/noryx_holo_controller.dart';
import '../holo/noryx_holo_entity.dart';
import '../models/models_screen.dart';

class SecurityScreen extends StatefulWidget {
  const SecurityScreen({super.key});

  @override
  State<SecurityScreen> createState() => _SecurityScreenState();
}

class _SecurityScreenState extends State<SecurityScreen> with WidgetsBindingObserver, RouteAware {
  final _voice = VoiceService();
  late final StreamSubscription _wakeSubscription;
  late Future<bool> _kwsPack;
  late Future<NoryxSpeakerStatus> _speakerStatus;
  bool _arming = false;
  bool _armed = false;
  bool _wakeDetected = false;
  Route<dynamic>? _subscribedRoute;
  String _wakeTestStatus = 'STOPPED · microphone is not in use';
  bool _recordingSample = false;
  String _ownerVoiceStatus = 'Record 5 short samples to personalize voice recognition (AES-256-GCM encrypted).';
  bool _ownerModelReady = false;
  bool _ownerEnrolled = false;
  double _ownerThreshold = OwnerVoiceService.instance.threshold;
  AssistantHoloState _enrollHoloState = AssistantHoloState.idle;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _kwsPack = _voice.canArmWakeWord();
    _speakerStatus = NoryxSpeakerBridge.instance.status();
    unawaited(_refreshOwnerVoiceState());
    _wakeSubscription = _voice.wakeEvents.listen(
      (detection) {
        if (!mounted) return;
        setState(() {
          _wakeDetected = true;
          _armed = false;
          _wakeTestStatus = 'DETECTED: ${detection.keyword}. Capture stopped. No command was recorded or executed.';
        });
      },
      onError: (Object error, StackTrace stack) {
        if (!mounted) return;
        setState(() {
          _armed = false;
          _wakeTestStatus = 'STOPPED SAFELY: ${error.toString()}';
        });
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && route != _subscribedRoute) {
      if (_subscribedRoute != null) noryxRouteObserver.unsubscribe(this);
      _subscribedRoute = route;
      noryxRouteObserver.subscribe(this, route);
    }
  }

  @override
  void didPushNext() => _stopDiagnostic('STOPPED · another screen was opened');

  @override
  void didPop() => _stopDiagnostic('STOPPED · Security Centre was closed');

  void _stopDiagnostic(String reason) => unawaited(_stopDiagnosticSafely(reason));

  Future<void> _stopDiagnosticSafely(String reason) async {
    try {
      if (_voice.isArmed || _arming) await _voice.stop();
      if (mounted) {
        setState(() {
          _armed = false;
          _wakeTestStatus = reason;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _armed = false;
          _wakeTestStatus = 'STOP REQUEST FAILED · $error';
        });
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    _stopDiagnostic('STOPPED · app left the foreground');
  }

  Future<bool> _ensureRuntimePermissions() async {
    var microphone = await Permission.microphone.status;
    if (!microphone.isGranted) microphone = await Permission.microphone.request();
    if (!microphone.isGranted) {
      _showPermissionFailure('Microphone permission was not granted. No audio capture was started.');
      return false;
    }

    var notifications = await Permission.notification.status;
    if (!notifications.isGranted) notifications = await Permission.notification.request();
    if (!notifications.isGranted) {
      _showPermissionFailure('Notification permission was not granted. Android can run a foreground service without drawer notification permission, but NORYX deliberately requires a drawer-visible notification and Stop control before microphone capture.');
      return false;
    }
    return true;
  }

  void _showPermissionFailure(String message) {
    if (!mounted) return;
    setState(() => _wakeTestStatus = message);
  }

  Future<void> _startWakeTest() async {
    if (_arming || _armed) return;
    _wakeDetected = false;
    setState(() { _arming = true; _wakeTestStatus = 'VERIFYING MODEL PACK'; });
    try {
      final ready = await _voice.canArmWakeWord();
      if (!mounted) return;
      if (!ready) {
        setState(() => _wakeTestStatus = 'BLOCKED · download "Zipformer2 GigaSpeech 3.3M (EN)" in Model Manager first.');
        return;
      }
      final permitted = await _ensureRuntimePermissions();
      if (!mounted || !permitted) return;
      await _voice.arm();
      if (!mounted) return;
      setState(() {
        _armed = _voice.isArmed;
        _wakeTestStatus = _armed
            ? 'ARMED · local wake-word model only · no ASR, owner verification or commands'
            : 'STOPPED · activation did not remain active';
      });
    } catch (error) {
      // A valid keyword can arrive in the narrow interval after AudioRecord
      // starts but before startArmed() completes its final state transition.
      // Preserve the detection event instead of overwriting it with the
      // expected startup-cancellation exception from the fail-closed stop.
      if (mounted && !_wakeDetected) {
        setState(() => _wakeTestStatus = 'START FAILED · $error');
      }
    } finally {
      if (mounted) setState(() => _arming = false);
    }
  }

  Future<void> _stopWakeTest() async {
    if (!_armed && !_arming) return;
    setState(() { _arming = true; _wakeTestStatus = 'STOPPING MICROPHONE'; });
    try {
      await _voice.stop();
      if (mounted) setState(() { _armed = false; _wakeTestStatus = 'STOPPED · microphone is not in use'; });
    } catch (error) {
      if (mounted) setState(() { _armed = false; _wakeTestStatus = 'STOP REQUEST FAILED · $error'; });
    } finally {
      if (mounted) setState(() => _arming = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    noryxRouteObserver.unsubscribe(this);
    unawaited(_wakeSubscription.cancel());
    unawaited(_voice.dispose());
    super.dispose();
  }

  Future<void> _refreshOwnerVoiceState() async {
    final model = await OwnerVoiceService.instance.inspectActiveSpeakerModel();
    final enrolled = await OwnerVoiceService.instance.hasEnrolledProfile();
    if (!mounted) return;
    setState(() {
      _ownerModelReady = model != null;
      _ownerEnrolled = enrolled;
      _speakerStatus = NoryxSpeakerBridge.instance.status();
    });
  }

  Future<void> _recordEnrollmentSample() async {
    if (_recordingSample || _armed) return;
    final ok = await _ensureRuntimePermissions();
    if (!mounted || !ok) return;
    setState(() {
      _recordingSample = true;
      _enrollHoloState = AssistantHoloState.verifyingOwner;
      _ownerVoiceStatus = 'Listening (4 seconds)… speak the prompt above clearly.';
    });
    try {
      final audio = await NoryxVoiceAssistantService.instance
          .captureSingleUtterance(duration: const Duration(seconds: 4));
      final res = await OwnerVoiceService.instance.addEnrollmentSample(audio);
      audio.fillRange(0, audio.length, 0);
      if (!mounted) return;
      setState(() {
        _ownerVoiceStatus = res.message;
        _enrollHoloState = res.accepted ? AssistantHoloState.executing : AssistantHoloState.error;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _ownerVoiceStatus = 'Enrollment capture failed: $error';
          _enrollHoloState = AssistantHoloState.error;
        });
      }
    } finally {
      if (mounted) setState(() => _recordingSample = false);
    }
  }

  Future<void> _saveEnrolledProfile() async {
    setState(() {
      _recordingSample = true;
      _enrollHoloState = AssistantHoloState.interpretingCommand;
      _ownerVoiceStatus = 'Encrypting & saving voice centroid to Android Keystore…';
    });
    try {
      final saved = await OwnerVoiceService.instance.finalizeAndSaveEnrollment();
      if (!mounted) return;
      setState(() {
        _ownerEnrolled = true;
        _enrollHoloState = AssistantHoloState.idle;
        _speakerStatus = NoryxSpeakerBridge.instance.status();
        _ownerVoiceStatus =
            'Owner voice enrolled (mean consistency ${saved.meanConsistency.toStringAsFixed(2)}, AES-256-GCM encrypted). Raw audio discarded.';
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _ownerVoiceStatus = 'Save failed: $error';
          _enrollHoloState = AssistantHoloState.error;
        });
      }
    } finally {
      if (mounted) setState(() => _recordingSample = false);
    }
  }

  Future<void> _testOwnerVoice() async {
    if (_recordingSample || _armed) return;
    final ok = await _ensureRuntimePermissions();
    if (!mounted || !ok) return;
    setState(() {
      _recordingSample = true;
      _enrollHoloState = AssistantHoloState.verifyingOwner;
      _ownerVoiceStatus = 'Speak any short sentence (3 seconds) to test recognition…';
    });
    try {
      final audio = await NoryxVoiceAssistantService.instance
          .captureSingleUtterance(duration: const Duration(seconds: 3));
      final res = await OwnerVoiceService.instance.verifyAudio(audio);
      audio.fillRange(0, audio.length, 0);
      if (!mounted) return;
      setState(() {
        _ownerVoiceStatus = '${res.reason} (${res.voicedSeconds.toStringAsFixed(1)}s voiced)';
        _enrollHoloState = res.accepted ? AssistantHoloState.speaking : AssistantHoloState.error;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _ownerVoiceStatus = 'Voice test failed: $error';
          _enrollHoloState = AssistantHoloState.error;
        });
      }
    } finally {
      if (mounted) setState(() => _recordingSample = false);
    }
  }

  Widget _ownerEnrollmentCard() {
    final svc = OwnerVoiceService.instance;
    final pending = svc.pendingSampleCount;
    final promptIndex = pending < kOwnerEnrollmentPrompts.length
        ? pending
        : kOwnerEnrollmentPrompts.length - 1;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'OWNER VOICE ENROLLMENT (M011)',
              style: TextStyle(
                color: NoryxTheme.goldInk,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.0,
              ),
            ),
            const SizedBox(height: 8),
            Center(
              child: Container(
                width: 156,
                height: 156,
                decoration: BoxDecoration(
                  color: const Color(0xFF0A0A0C),
                  borderRadius: BorderRadius.circular(24),
                ),
                alignment: Alignment.center,
                child: NoryxHoloEntity(
                  size: 136,
                  state: _enrollHoloState,
                  energyListenable: NoryxVoiceAssistantService.instance.audioEnergy,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _ownerModelReady
                  ? (_ownerEnrolled
                      ? 'Status: Owner profile enrolled · ready to match voice.'
                      : 'Status: Speaker model ready · record $pending/${OwnerVoiceService.requiredSamples} samples.')
                  : 'Status: Speaker embedding model not downloaded yet.',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
            ),
            const SizedBox(height: 6),
            if (!_ownerModelReady)
              FilledButton.tonalIcon(
                onPressed: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const ModelsScreen()),
                  );
                  await _refreshOwnerVoiceState();
                },
                icon: const Icon(Icons.download_outlined, size: 16),
                label: const Text('Download WeSpeaker CAM++ in Model Manager'),
              )
            else ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: NoryxTheme.solarSoft,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFE6C25A)),
                ),
                child: Text(
                  'Prompt ${promptIndex + 1}/${OwnerVoiceService.requiredSamples}:\n“${kOwnerEnrollmentPrompts[promptIndex]}”',
                  style: const TextStyle(fontSize: 12, color: NoryxTheme.ink, height: 1.35),
                ),
              ),
              const SizedBox(height: 8),
              Text(_ownerVoiceStatus, style: const TextStyle(fontSize: 12, height: 1.35)),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _recordingSample ? null : _recordEnrollmentSample,
                    icon: const Icon(Icons.mic, size: 16),
                    label: Text(_recordingSample ? 'Recording…' : 'Record sample ($pending/${OwnerVoiceService.requiredSamples})'),
                  ),
                  if (svc.hasEnoughSamples)
                    FilledButton.tonalIcon(
                      onPressed: _recordingSample ? null : _saveEnrolledProfile,
                      icon: const Icon(Icons.lock_outline, size: 16),
                      label: const Text('Save encrypted profile'),
                    ),
                  if (_ownerEnrolled)
                    OutlinedButton.icon(
                      onPressed: _recordingSample ? null : _testOwnerVoice,
                      icon: const Icon(Icons.hearing_outlined, size: 16),
                      label: const Text('Test my voice'),
                    ),
                  if (pending > 0)
                    TextButton(
                      onPressed: _recordingSample
                          ? null
                          : () {
                              svc.cancelEnrollment();
                              setState(() {
                                _enrollHoloState = AssistantHoloState.idle;
                                _ownerVoiceStatus = 'Enrollment samples cleared.';
                              });
                            },
                      child: const Text('Cancel'),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Text('Match threshold', style: TextStyle(fontSize: 11, color: NoryxTheme.inkSecondary)),
                  Expanded(
                    child: Slider(
                      value: _ownerThreshold,
                      min: 0.25,
                      max: 0.85,
                      divisions: 12,
                      label: _ownerThreshold.toStringAsFixed(2),
                      onChanged: (v) {
                        svc.setThreshold(v);
                        setState(() => _ownerThreshold = v);
                      },
                    ),
                  ),
                  Text(_ownerThreshold.toStringAsFixed(2), style: const TextStyle(fontSize: 11)),
                ],
              ),
            ],
            const Text(
              'Personalization only: speaker matching never replaces Android BiometricPrompt or call confirmation. Raw audio is discarded immediately after computing the embedding.',
              style: TextStyle(fontSize: 11, color: NoryxTheme.inkTertiary, height: 1.35),
            ),
          ],
        ),
      ),
    );
  }

  Widget _lockScreenWakeSettingsCard() => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'LOCK-SCREEN WAKE & SIRI-LIKE STANDBY',
                style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 0.8),
              ),
              const SizedBox(height: 8),
              const Text(
                'Android 16 reserves always-off hardware DSP hotword ("Hey Siri" / "Hey Google") for privileged pre-installed system apps. NORYX uses the closest non-root approach: a lightweight foreground wake listener (~5.2 MiB Zipformer2 "Hey NORYX") that stays armed while locked and launches the golden particle entity over the lock screen.',
                style: TextStyle(fontSize: 12, height: 1.4, color: NoryxTheme.inkSecondary),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => AndroidBridge().openFullScreenIntentSettings(),
                    icon: const Icon(Icons.lock_open_outlined, size: 16),
                    label: const Text('Lock-screen wake access'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => AndroidBridge().openBatterySettings(),
                    icon: const Icon(Icons.battery_saver_outlined, size: 16),
                    label: const Text('Keep awake in battery'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => AndroidBridge().openAssistantSettings(),
                    icon: const Icon(Icons.assistant_outlined, size: 16),
                    label: const Text('Default assistant settings'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Security centre')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          _ownerEnrollmentCard(),
          const SizedBox(height: 8),
          _lockScreenWakeSettingsCard(),
          const SizedBox(height: 8),
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('ACTION SECURITY', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 1.0)),
                SizedBox(height: 8),
                Text(
                  'Interactive UI is the only currently authorized action source for high-risk actions. Language-model and background device actions are denied by the central policy. Calls require selecting an exact resolved contact/number and a fresh one-time confirmation; NORYX opens ACTION_DIAL only and never places a call directly. Confirmation challenges expire after two minutes and cannot be replayed. AndroidX BiometricPrompt + Keystore auth-per-use protects sensitive actions in Operating Agent.',
                  style: TextStyle(height: 1.45),
                ),
              ]),
            ),
          ),
          FutureBuilder<bool>(
            future: _kwsPack,
            builder: (context, snapshot) {
              final ready = snapshot.data == true;
              final state = snapshot.connectionState != ConnectionState.done
                  ? 'CHECKING MODEL PACK'
                  : ready
                      ? 'FILE STRUCTURE AND SHA-256 VERIFIED · NATIVE RUNTIME NOT YET VERIFIED'
                      : 'MODEL PACK MISSING OR INVALID';
              return Card(
                child: ListTile(
                  leading: const Icon(Icons.graphic_eq),
                  title: const Text('Wake-word model'),
                  subtitle: Text(state),
                  trailing: Icon(
                    ready ? Icons.verified_outlined : Icons.lock_outline,
                    color: ready ? NoryxTheme.success : null,
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('LOCAL WAKE-WORD DIAGNOSTIC', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 1.1)),
                const SizedBox(height: 8),
                Text(_wakeTestStatus, style: const TextStyle(height: 1.45)),
                const SizedBox(height: 14),
                Row(children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _arming || _armed ? null : _startWakeTest,
                      icon: _arming ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.mic),
                      label: Text(_arming ? 'Please wait' : 'Start wake test'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _armed && !_arming ? _stopWakeTest : null,
                      icon: const Icon(Icons.stop_circle_outlined),
                      label: const Text('Stop'),
                    ),
                  ),
                ]),
                const SizedBox(height: 8),
                const Text(
                  'This is a diagnostic stage only. It starts the microphone only after an explicit tap and required permissions. After a wake hit, capture stops. The command is not recorded, speaker identity is not checked, and no phone action is executed.',
                  style: TextStyle(fontSize: 12, color: NoryxTheme.inkSecondary, height: 1.4),
                ),
              ]),
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: ListTile(
              leading: const Icon(Icons.record_voice_over_outlined),
              title: const Text('Owner voice verification'),
              subtitle: Text(
                _ownerEnrolled
                    ? 'ENROLLED · personalization gate active (NOT biometric auth)'
                    : _ownerModelReady
                        ? 'READY TO ENROLL · record 5 samples above'
                        : 'NEEDS MODEL · download WeSpeaker CAM++ in Model Manager',
              ),
              trailing: Icon(
                _ownerEnrolled ? Icons.verified_user_outlined : Icons.lock_outline,
                color: _ownerEnrolled ? NoryxTheme.success : null,
              ),
            ),
          ),
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'A wake phrase is not proof of identity. Production voice commands remain disabled until speaker embedding, guided owner enrollment, encrypted profile storage, calibrated verification, replay mitigation, command capture and negative tests are complete. NORYX will not silently downgrade to unauthenticated execution.',
                style: TextStyle(height: 1.45),
              ),
            ),
          ),
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Microphone policy: STOPPED means no capture, wake detection, ASR or TTS. The diagnostic ARMED state runs only the local KWS model. Capture begins only while NORYX is visible and after microphone permission plus NORYX’s stricter notification-visibility policy are satisfied. Android requires the microphone foreground-service type and RECORD_AUDIO permission; Android 13+ does not technically require POST_NOTIFICATIONS to launch the service, but NORYX requires it so the ongoing notification and Stop control remain visible in the drawer. Raw audio is streamed in memory and is not written to disk or the runtime journal.',
                style: TextStyle(height: 1.45),
              ),
            ),
          ),
          const Card(
            child: ListTile(
              leading: Icon(Icons.fingerprint),
              title: Text('Device authentication (M016)'),
              subtitle: Text('AndroidX BiometricPrompt + Keystore auth-per-use wired via FlutterFragmentActivity in Operating Agent.'),
            ),
          ),
          FutureBuilder<NoryxSpeakerStatus>(
            future: _speakerStatus,
            builder: (context, snapshot) {
              final s = snapshot.data;
              return Card(
                child: ListTile(
                  leading: const Icon(Icons.lock_person_outlined),
                  title: const Text('Encrypted speaker store (M011)'),
                  subtitle: Text(
                    s == null
                        ? (snapshot.hasError ? 'Native store unavailable: ${snapshot.error}' : 'Checking encrypted store…')
                        : 'Store ready · ${s.profileCount} profile(s) · ${s.encryption}\nEmbedding runtime: Dart sherpa_onnx (WeSpeaker/3D-Speaker ONNX) · Auth privilege: NONE',
                  ),
                  trailing: (s?.profileCount ?? 0) > 0
                      ? IconButton(
                          icon: const Icon(Icons.delete_outline),
                          tooltip: 'Delete all speaker profiles',
                          onPressed: () async {
                            await NoryxSpeakerBridge.instance.deleteAllProfiles();
                            if (mounted) {
                              setState(() {
                                _ownerEnrolled = false;
                                _speakerStatus = NoryxSpeakerBridge.instance.status();
                              });
                            }
                          },
                        )
                      : null,
                ),
              );
            },
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.accessibility_new),
              title: const Text('Accessibility controls'),
              subtitle: const Text('Optional. Enable manually in Android settings.'),
              onTap: () => AndroidBridge().openAccessibilitySettings(),
            ),
          ),
        ]),
      );
}
