import 'dart:async';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/bridges/noryx_speaker_bridge.dart';
import '../../core/navigation/noryx_route_observer.dart';
import '../../core/services/android_bridge.dart';
import '../../core/services/voice_service.dart';

class SecurityScreen extends StatefulWidget {
  const SecurityScreen({super.key});

  @override
  State<SecurityScreen> createState() => _SecurityScreenState();
}

class _SecurityScreenState extends State<SecurityScreen> with WidgetsBindingObserver, RouteAware {
  final _voice = VoiceService();
  late final StreamSubscription _wakeSubscription;
  late Future<bool> _kwsPack;
  bool _arming = false;
  bool _armed = false;
  bool _wakeDetected = false;
  Route<dynamic>? _subscribedRoute;
  String _wakeTestStatus = 'STOPPED · microphone is not in use';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _kwsPack = _voice.canArmWakeWord();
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
        setState(() => _wakeTestStatus = 'BLOCKED · import a compatible, hash-verified Zipformer2 KWS pack first.');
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

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Security centre')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('ACTION SECURITY', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 1.0)),
                SizedBox(height: 8),
                Text(
                  'Interactive UI is the only currently authorized action source. Language-model, background and voice-originated device actions are denied by the central policy. Calls require selecting an exact resolved contact/number and a fresh one-time confirmation; NORYX opens ACTION_DIAL only and never places a call directly. Confirmation challenges expire after two minutes and cannot be replayed. Biometric authentication is not implemented, so unsupported high-risk actions remain unavailable.',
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
                    color: ready ? Colors.lightGreenAccent : null,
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
                  style: TextStyle(fontSize: 12, color: Colors.white70, height: 1.4),
                ),
              ]),
            ),
          ),
          const SizedBox(height: 8),
          FutureBuilder<bool>(
            future: _voice.isOwnerVerificationOperational,
            builder: (context, snapshot) => Card(
              child: ListTile(
                leading: const Icon(Icons.record_voice_over_outlined),
                title: const Text('Owner voice verification'),
                subtitle: Text(snapshot.data == true ? 'OPERATIONAL' : 'NOT OPERATIONAL · enrollment/runtime unavailable'),
                trailing: const Icon(Icons.lock_outline),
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
            future: NoryxSpeakerBridge.instance.status(),
            builder: (context, snapshot) {
              final s = snapshot.data;
              return Card(
                child: ListTile(
                  leading: const Icon(Icons.lock_person_outlined),
                  title: const Text('Encrypted speaker store (M011)'),
                  subtitle: Text(
                    s == null
                        ? (snapshot.hasError ? 'Native store unavailable: ${snapshot.error}' : 'Checking encrypted store…')
                        : 'Store ready · ${s.profileCount} profile(s) · ${s.encryption}\nEmbedding engine: ${s.embeddingEngineAttached ? "attached" : "awaiting validated model"} · Auth privilege: NONE',
                  ),
                  trailing: (s?.profileCount ?? 0) > 0
                      ? IconButton(
                          icon: const Icon(Icons.delete_outline),
                          tooltip: 'Delete all speaker profiles',
                          onPressed: () async {
                            await NoryxSpeakerBridge.instance.deleteAllProfiles();
                            if (mounted) setState(() {});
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
