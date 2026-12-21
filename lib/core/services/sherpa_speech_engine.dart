import 'dart:async';
import '../models/kws_model_pack.dart';
import '../models/kws_runtime_policy.dart';
import '../models/voice_audio_frame.dart';
import '../models/wake_word_detection.dart';
import 'android_bridge.dart';
import 'model_store.dart';
import 'pcm16_decoder.dart';
import 'sherpa_kws_worker.dart';

/// Armed-mode local KWS pipeline. It never performs ASR or device actions.
/// A detected wake phrase ends this test-stage capture; owner verification and
/// command capture must be implemented and verified before production use.
class SherpaSpeechEngine {
  SherpaSpeechEngine({AndroidBridge? bridge}) : _bridge = bridge ?? AndroidBridge();

  final AndroidBridge _bridge;
  final StreamController<WakeWordDetection> _wakeEvents = StreamController.broadcast();
  SherpaKwsWorker? _worker;
  KwsModelPackLease? _activePackLease;
  StreamSubscription<Object?>? _audioSubscription;
  StreamSubscription<String>? _workerSubscription;
  Completer<void>? _captureStarted;
  Completer<void>? _startFinished;
  bool _armed = false;
  bool _starting = false;
  bool _disposed = false;
  DateTime? _lastDetection;
  int _operationEpoch = 0;
  final VoiceAudioSequenceGuard _sequenceGuard = VoiceAudioSequenceGuard();
  Object? _startupError;
  Timer? _resourceMonitor;
  bool _resourceCheckInProgress = false;
  bool _captureStopUncertain = false;
  bool _intentionalCaptureStopPending = false;
  bool _acceptAudioFrames = false;
  int _nativeStoppedGeneration = 0;
  String? _activeCaptureId;
  Completer<void>? _captureStopped;
  Future<void>? _nativeStopOperation;
  Future<void>? _stopOperation;

  bool get isArmed => _armed;
  Stream<WakeWordDetection> get wakeEvents => _wakeEvents.stream;

  Future<KwsModelPack?> inspectWakeWordPack() async {
    if (_disposed) return null;
    // ModelStore serializes inspection with imports and restores the last
    // complete pack after an interrupted directory replacement.
    return ModelStore().inspectKwsPack();
  }

  Future<bool> canArmWakeWord() async => await inspectWakeWordPack() != null;

  Future<void> startArmed() async {
    if (_disposed) throw StateError('Voice engine has been disposed.');
    if (_captureStopUncertain) {
      throw StateError('The previous Android microphone stop was not confirmed. Retry Stop before re-arming.');
    }
    if (_armed) return;
    if (_starting) throw StateError('Voice activation is already starting.');

    _starting = true;
    final epoch = ++_operationEpoch;
    final captureStarted = Completer<void>();
    final startFinished = Completer<void>();
    _captureStarted = captureStarted;
    _startFinished = startFinished;
    _startupError = null;
    _sequenceGuard.reset();
    final captureId = '${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}-${identityHashCode(this).toRadixString(16)}-${epoch.toRadixString(16)}';
    _activeCaptureId = captureId;

    SherpaKwsWorker? worker;
    KwsModelPackLease? packLease;
    StreamSubscription<Object?>? audioSubscription;
    StreamSubscription<String>? workerSubscription;
    try {
      // Hold the model-store lock from inspection through worker shutdown.
      // This prevents a concurrent Model Manager import/recovery from
      // replacing the directory while sherpa is resolving its model paths.
      packLease = await ModelStore().acquireKwsPackLease();
      _ensureCurrent(epoch);
      final pack = packLease?.pack;
      if (pack == null || packLease == null) {
        throw StateError('A complete, hash-verified KWS model pack is required. Microphone remains stopped.');
      }
      _activePackLease = packLease;
      await _requireResourceAdmission(pack.totalBytes);
      _ensureCurrent(epoch);

      final activeWorker = SherpaKwsWorker(maxOutstandingFrames: 4);
      worker = activeWorker;
      await activeWorker.start(pack);
      _ensureCurrent(epoch);
      await _requireResourceAdmission(pack.totalBytes);
      _ensureCurrent(epoch);

      _acceptAudioFrames = true;
      workerSubscription = activeWorker.detections.listen(
        _handleDetection,
        onError: (Object error, StackTrace stack) {
          _reportCaptureFailure(error, stack, captureStarted);
        },
      );

      // Attach the consumer before asking Android for microphone access.
      audioSubscription = _bridge.voiceCaptureEvents.listen(
        (event) => _handleAudioEvent(event, activeWorker, captureStarted, captureId),
        onError: (Object error, StackTrace stack) =>
            _reportCaptureFailure(error, stack, captureStarted),
      );

      await _bridge.startVoiceCapture(captureId: captureId).timeout(const Duration(seconds: 5));
      _captureStopUncertain = true;
      await captureStarted.future.timeout(const Duration(seconds: 8));
      _ensureCurrent(epoch);
      if (_startupError != null) {
        throw StateError('Android microphone capture did not start: $_startupError');
      }

      _worker = activeWorker;
      _workerSubscription = workerSubscription;
      _audioSubscription = audioSubscription;
      _armed = true;
      _lastDetection = null;
      _startResourceMonitor(pack.totalBytes, epoch);
      worker = null;
      workerSubscription = null;
      audioSubscription = null;
    } catch (_) {
      _armed = false;
      _acceptAudioFrames = false;
      _resourceMonitor?.cancel();
      _resourceMonitor = null;
      // Request microphone shutdown before detaching the consumer. If Android
      // has not confirmed stop, retain this listener for a delayed ACK.
      var nativeStopConfirmed = false;
      try {
        await _requestNativeCaptureStop();
        nativeStopConfirmed = true;
      } catch (_) {}
      try {
        await workerSubscription?.cancel();
      } catch (_) {}

      var workerStopped = worker == null;
      try {
        await worker?.dispose();
        workerStopped = true;
      } catch (_) {
        // An unconfirmed isolate exit means native code may still hold model
        // paths. Retain both worker and model-store lease for a later retry.
        _worker = worker;
        _workerSubscription = null;
        _activePackLease = packLease;
      }
      if (nativeStopConfirmed || !_captureStopUncertain) {
        try {
          await audioSubscription?.cancel();
        } catch (_) {
          _audioSubscription = audioSubscription;
          audioSubscription = null;
        }
      } else if (audioSubscription != null) {
        _audioSubscription = audioSubscription;
        audioSubscription = null;
      }
      if (workerStopped) {
        if (identical(_worker, worker)) _worker = null;
        if (identical(_activePackLease, packLease)) _activePackLease = null;
        try {
          await packLease?.close();
        } catch (_) {}
      }
      rethrow;
    } finally {
      _starting = false;
      _captureStarted = null;
      _startupError = null;
      if (!startFinished.isCompleted) startFinished.complete();
      _startFinished = null;
      _scheduleIdleAudioDetach();
    }
  }

  void _ensureCurrent(int epoch) {
    if (_disposed || epoch != _operationEpoch) {
      throw StateError('Voice arming was cancelled.');
    }
  }

  void _handleAudioEvent(
    Object? event,
    SherpaKwsWorker worker,
    Completer<void> captureStarted,
    String expectedCaptureId,
  ) {
    if (event is Map && event['captureId'] != expectedCaptureId) {
      // A previous Android Service instance can finish its AudioRecord reader
      // after an Activity/Flutter engine recreation. Never let its terminal
      // event acknowledge a newer capture session.
      return;
    }
    if (event is! Map) {
      _reportCaptureFailure(
        const FormatException('Android microphone stream emitted a malformed event.'),
        StackTrace.current,
        captureStarted,
      );
      return;
    }
    final type = event['type'];
    if (type == 'status') {
      if (event['status'] == 'capturing') {
        _captureStopUncertain = true;
        if (!captureStarted.isCompleted) captureStarted.complete();
      } else if (event['status'] == 'stopped') {
        _captureStopUncertain = false;
        _nativeStoppedGeneration++;
        final stopped = _captureStopped;
        if (stopped != null && !stopped.isCompleted) stopped.complete();
        if (_intentionalCaptureStopPending) {
          _intentionalCaptureStopPending = false;
        } else if (!captureStarted.isCompleted) {
          _reportCaptureFailure(
            StateError('Android microphone service stopped before capture became active.'),
            StackTrace.current,
            captureStarted,
          );
        } else {
          // The notification Stop action and OEM/service failures can stop the
          // native capture independently of Dart, including the narrow startup
          // window after the first captured event but before _armed is set.
          _reportRuntimeFailure(
            StateError('Android microphone capture stopped outside the NORYX controls.'),
            StackTrace.current,
          );
        }
        _scheduleIdleAudioDetach();
      }
      return;
    }
    if (type == 'error') {
      _reportCaptureFailure(
        StateError('Android voice capture failed: ${event['code'] ?? 'VOICE_CAPTURE_FAILED'}'),
        StackTrace.current,
        captureStarted,
      );
      return;
    }
    if (type != 'audio' || !_acceptAudioFrames) return;

    try {
      final frame = VoiceAudioFrame.fromEvent(event);
      _sequenceGuard.accept(frame);
      worker.addPcm(decodePcm16Le(frame.pcm16));
    } catch (error, stack) {
      _reportCaptureFailure(error, stack, captureStarted);
    }
  }

  void _scheduleIdleAudioDetach() {
    // A previously timed-out stop may acknowledge later. Keep the EventChannel
    // attached until that ACK is observed, then release the idle subscription.
    scheduleMicrotask(() {
      if (!_armed && !_starting && !_captureStopUncertain && _worker == null) {
        final subscription = _audioSubscription;
        _audioSubscription = null;
        unawaited(subscription?.cancel());
      }
    });
  }

  void _reportCaptureFailure(Object error, StackTrace stack, Completer<void> captureStarted) {
    if (!_wakeEvents.isClosed) _wakeEvents.addError(error, stack);
    if (!captureStarted.isCompleted) {
      _startupError = error;
      captureStarted.complete();
    } else if (_armed || _starting) {
      _startupError ??= error;
      _stopAfterFailure();
    }
  }

  Future<void> _requestNativeCaptureStop() {
    // Startup cancellation, wake detection, the Security Centre Stop button,
    // and a native runtime failure can converge on shutdown simultaneously.
    // Share one acknowledgement future so concurrent callers cannot replace
    // each other's Completer and accidentally wait until timeout.
    final active = _nativeStopOperation;
    if (active != null) return active;
    final operation = _requestNativeCaptureStopInternal();
    _nativeStopOperation = operation;
    return operation.whenComplete(() {
      if (identical(_nativeStopOperation, operation)) _nativeStopOperation = null;
    });
  }

  Future<void> _requestNativeCaptureStopInternal() async {
    final captureMayStillBeActive = _captureStopUncertain;
    final stoppedGenerationBeforeRequest = _nativeStoppedGeneration;
    final captureId = _activeCaptureId;
    if (captureId == null) {
      if (captureMayStillBeActive) {
        throw StateError('The active microphone session has no correlation ID.');
      }
      return;
    }

    final stopped = Completer<void>();
    _captureStopped = stopped;
    _intentionalCaptureStopPending = true;
    var stopRequestDispatched = false;
    try {
      // MainActivity registers this session ID against the process-wide
      // AudioRecord reader before requesting Service teardown. Android emits
      // STOPPED only after that reader exits, even across Service instances.
      stopRequestDispatched = await _bridge
          .stopVoiceCapture(captureId: captureId)
          .timeout(const Duration(seconds: 3));
      final acknowledgementAlreadyArrived =
          _nativeStoppedGeneration > stoppedGenerationBeforeRequest;
      if ((stopRequestDispatched || captureMayStillBeActive) &&
          !acknowledgementAlreadyArrived) {
        await stopped.future.timeout(const Duration(seconds: 4));
      }
      if (_captureStopUncertain) {
        throw StateError('Android has not confirmed that the AudioRecord reader exited.');
      }
      _intentionalCaptureStopPending = false;
      if (_nativeStoppedGeneration > stoppedGenerationBeforeRequest &&
          _activeCaptureId == captureId) {
        _activeCaptureId = null;
      }
    } catch (_) {
      final acknowledgementArrived =
          _nativeStoppedGeneration > stoppedGenerationBeforeRequest;
      if (acknowledgementArrived) {
        _captureStopUncertain = false;
        if (_activeCaptureId == captureId) _activeCaptureId = null;
      } else if (stopRequestDispatched || captureMayStillBeActive) {
        _captureStopUncertain = true;
      }
      if (!stopRequestDispatched && !captureMayStillBeActive &&
          _nativeStoppedGeneration == stoppedGenerationBeforeRequest) {
        _intentionalCaptureStopPending = false;
        if (_activeCaptureId == captureId) _activeCaptureId = null;
      }
      rethrow;
    } finally {
      if (stopped.isCompleted || !_captureStopUncertain) {
        _intentionalCaptureStopPending = false;
      }
      if (identical(_captureStopped, stopped)) _captureStopped = null;
    }
  }

  Future<void> _requireResourceAdmission(int modelBytes) async {
    final device = await _bridge.getDeviceInfo().timeout(const Duration(seconds: 3));
    final assessment = KwsRuntimePolicy.assess(device: device, modelBytes: modelBytes);
    if (!assessment.accepted) throw StateError(assessment.reason);
  }

  void _startResourceMonitor(int modelBytes, int epoch) {
    _resourceMonitor?.cancel();
    _resourceMonitor = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_armed || _disposed || epoch != _operationEpoch || _resourceCheckInProgress) return;
      _resourceCheckInProgress = true;
      unawaited(_pollResourceAdmission(modelBytes, epoch));
    });
  }

  Future<void> _pollResourceAdmission(int modelBytes, int epoch) async {
    try {
      await _requireResourceAdmission(modelBytes);
    } catch (error, stack) {
      if (_armed && !_disposed && epoch == _operationEpoch) {
        _reportRuntimeFailure(error, stack);
      }
    } finally {
      _resourceCheckInProgress = false;
    }
  }

  void _reportRuntimeFailure(Object error, StackTrace stack) {
    if (!_wakeEvents.isClosed) _wakeEvents.addError(error, stack);
    _stopAfterFailure();
  }

  void _stopAfterFailure() {
    unawaited(stop().catchError((Object error, StackTrace stack) {
      if (!_wakeEvents.isClosed) _wakeEvents.addError(error, stack);
    }));
  }

  void _handleDetection(String keyword) {
    final now = DateTime.now();
    final previous = _lastDetection;
    if (previous != null && now.difference(previous) < const Duration(seconds: 3)) return;
    _lastDetection = now;
    if (!_wakeEvents.isClosed) {
      _wakeEvents.add(WakeWordDetection(keyword: keyword, detectedAt: now));
    }
    // A wake hit immediately closes the diagnostic capture window. No second
    // sentence is buffered and no owner command is passed to ASR or an action.
    _stopAfterFailureFree();
  }

  void _stopAfterFailureFree() {
    unawaited(stop().catchError((Object error, StackTrace stack) {
      if (!_wakeEvents.isClosed) _wakeEvents.addError(error, stack);
    }));
  }

  Future<void> stop() {
    final active = _stopOperation;
    if (active != null) return active;
    final operation = _stopInternal();
    _stopOperation = operation;
    return operation.whenComplete(() => _stopOperation = null);
  }

  Future<void> _stopInternal() async {
    _operationEpoch++;
    // Stop accepting PCM immediately, including while a start operation is
    // still unwinding and the native service stop is being acknowledged.
    _acceptAudioFrames = false;
    if (_starting) {
      _startupError ??= StateError('Voice arming was cancelled by the owner.');
      if (!(_captureStarted?.isCompleted ?? true)) _captureStarted!.complete();
      try {
        await _requestNativeCaptureStop();
      } catch (_) {}
      // Start-up contains bounded resource and worker waits. Wait for its
      // cleanup to settle before declaring STOPPED or touching the model lease.
      await _startFinished?.future.timeout(const Duration(seconds: 60));
      if (_starting) {
        throw StateError('KWS startup cleanup is still in progress; the model pack remains locked.');
      }
    }
    if (!_armed && _worker == null && _audioSubscription == null &&
        _activePackLease == null && !_captureStopUncertain) {
      return;
    }

    _armed = false;
    _acceptAudioFrames = false;
    _resourceMonitor?.cancel();
    _resourceMonitor = null;
    final audio = _audioSubscription;
    final workerEvents = _workerSubscription;
    final worker = _worker;
    final packLease = _activePackLease;
    _workerSubscription = null;

    Object? firstFailure;
    StackTrace? firstFailureStack;
    void recordFailure(Object error, StackTrace stack) {
      firstFailure ??= error;
      firstFailureStack ??= stack;
    }

    // Always ask Android to stop first. Keep EventChannel attached until the
    // native reader has confirmed release; onCancel is only a secondary stop.
    var nativeStopConfirmed = false;
    try {
      await _requestNativeCaptureStop();
      nativeStopConfirmed = true;
    } catch (error, stack) {
      recordFailure(error, stack);
    }
    nativeStopConfirmed = nativeStopConfirmed || !_captureStopUncertain;
    if (nativeStopConfirmed) {
      try {
        await audio?.cancel();
        if (identical(_audioSubscription, audio)) _audioSubscription = null;
      } catch (error, stack) {
        recordFailure(error, stack);
        _audioSubscription = audio;
      }
    } else {
      // Do not cancel the only listener that can receive a delayed STOPPED ACK.
      _audioSubscription = audio;
    }
    try {
      await workerEvents?.cancel();
    } catch (error, stack) {
      recordFailure(error, stack);
      _workerSubscription = workerEvents;
    }

    var workerStopped = worker == null;
    try {
      await worker?.dispose();
      workerStopped = true;
    } catch (error, stack) {
      recordFailure(error, stack);
    }

    if (workerStopped) {
      if (identical(_worker, worker)) _worker = null;
      if (identical(_activePackLease, packLease)) _activePackLease = null;
      try {
        await packLease?.close();
      } catch (error, stack) {
        recordFailure(error, stack);
        // Keep the lease handle: close() is idempotent and can be retried.
        _activePackLease = packLease;
      }
    } else {
      // Preserve the isolated worker and the filesystem lease if onExit was
      // not observed. A future Stop/Dispose call retries shutdown; imports are
      // deliberately blocked rather than racing native file handles.
      _worker = worker;
      _activePackLease = packLease;
    }

    _scheduleIdleAudioDetach();
    if (firstFailure != null) {
      Error.throwWithStackTrace(firstFailure!, firstFailureStack ?? StackTrace.current);
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    // Keep the event surface and retryable worker state alive if native isolate
    // shutdown cannot be confirmed. Disposal is terminal only after stop wins.
    await stop();
    _disposed = true;
    await _wakeEvents.close();
  }
}
