import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../models/kws_model_pack.dart';

/// Owns all sherpa FFI objects in a dedicated isolate. Only immutable paths,
/// bounded PCM frames, acknowledgements and scalar events cross the isolate.
class SherpaKwsWorker {
  SherpaKwsWorker({this.maxOutstandingFrames = 4, this.stopOnWake = true});

  final int maxOutstandingFrames;
  final bool stopOnWake;
  final StreamController<String> _detections = StreamController.broadcast();
  ReceivePort? _events;
  StreamSubscription<Object?>? _eventSubscription;
  Isolate? _isolate;
  SendPort? _commands;
  Completer<void>? _ready;
  Completer<void>? _exited;
  Future<void>? _stopOperation;
  int _pendingFrames = 0;
  int _nextFrameSequence = 0;
  int _framesProcessedByKws = 0;
  int _wakeHits = 0;
  final Set<int> _outstandingSequences = <int>{};
  bool _stopping = false;
  bool _disposed = false;

  Stream<String> get detections => _detections.stream;
  bool get isRunning => _isolate != null && _commands != null && !_stopping && !_disposed;
  int get pendingFrames => _pendingFrames;
  int get framesProcessedByKws => _framesProcessedByKws;
  int get wakeHits => _wakeHits;

  Future<void> start(
    KwsModelPack pack, {
    double keywordsScore = 1.8,
    double keywordsThreshold = 0.14,
    int maxActivePaths = 6,
  }) async {
    if (_disposed) throw StateError('KWS worker has already been disposed.');
    if (_isolate != null) throw StateError('KWS worker is already running.');
    _stopping = false;
    _pendingFrames = 0;
    _nextFrameSequence = 0;
    _framesProcessedByKws = 0;
    _wakeHits = 0;
    _outstandingSequences.clear();
    _ready = Completer<void>();
    _exited = Completer<void>();
    _events = ReceivePort();
    _eventSubscription = _events!.listen(_handleWorkerMessage);
    try {
      _isolate = await Isolate.spawn<Map<String, Object?>>(
        sherpaKwsWorkerMain,
        {
          'events': _events!.sendPort,
          'encoder': pack.encoder,
          'decoder': pack.decoder,
          'joiner': pack.joiner,
          'tokens': pack.tokens,
          'keywords': pack.keywords,
          'stopOnWake': stopOnWake,
          'keywordsScore': keywordsScore,
          'keywordsThreshold': keywordsThreshold,
          'maxActivePaths': maxActivePaths,
        },
        onError: _events!.sendPort,
        onExit: _events!.sendPort,
        debugName: 'NORYX-KWS',
      );
      await _ready!.future.timeout(const Duration(seconds: 30));
    } catch (_) {
      await stop();
      rethrow;
    }
  }

  void addPcm(Float32List samples) {
    if (!isRunning || samples.isEmpty) return;
    if (_pendingFrames >= maxOutstandingFrames) {
      throw StateError(
        'Local wake-word inference is falling behind the microphone stream. '
        'Capture will stop instead of buffering audio without a bound.',
      );
    }
    final sequence = _nextFrameSequence++;
    _outstandingSequences.add(sequence);
    _pendingFrames = _outstandingSequences.length;
    _commands!.send({'type': 'audio', 'sequence': sequence, 'samples': samples});
  }

  void _handleWorkerMessage(Object? message) {
    if (message == null) {
      if (!(_exited?.isCompleted ?? true)) _exited!.complete();
      if (!_stopping && (_ready?.isCompleted ?? false) && !_detections.isClosed) {
        _detections.addError(StateError('KWS isolate exited unexpectedly.'));
      }
      return;
    }
    if (message is List && message.length >= 2) {
      final error = StateError('KWS isolate failed: ${message.join(' ')}');
      if (!(_ready?.isCompleted ?? true)) {
        _ready!.completeError(error);
      } else if (!_detections.isClosed) {
        _detections.addError(error);
      }
      return;
    }
    if (message is! Map) return;
    switch (message['type']) {
      case 'ready':
        final port = message['commandPort'];
        if (port is SendPort) {
          _commands = port;
          if (!(_ready?.isCompleted ?? true)) _ready!.complete();
        } else if (!(_ready?.isCompleted ?? true)) {
          _ready!.completeError(StateError('KWS worker did not provide a command port.'));
        }
        break;
      case 'ack':
        final sequence = message['sequence'];
        if (sequence is! int || !_outstandingSequences.remove(sequence)) {
          if (!_detections.isClosed) {
            _detections.addError(StateError('KWS worker returned an invalid audio-frame acknowledgement.'));
          }
        }
        final processed = message['processed'];
        if (processed is int) {
          _framesProcessedByKws = processed;
        } else {
          _framesProcessedByKws++;
        }
        _pendingFrames = _outstandingSequences.length;
        break;
      case 'wake':
        final hits = message['wakeHits'];
        if (hits is int) {
          _wakeHits = hits;
        } else {
          _wakeHits++;
        }
        final keyword = message['keyword'];
        if (keyword is String && keyword.trim().isNotEmpty && !_detections.isClosed) {
          _detections.add(keyword.trim());
        }
        break;
      case 'error':
        final text = '${message['message'] ?? 'Unknown sherpa-onnx error'}';
        if (!(_ready?.isCompleted ?? true)) {
          _ready!.completeError(StateError(text));
        } else if (!_detections.isClosed) {
          _detections.addError(StateError(text));
        }
        break;
      case 'stopped':
        _commands = null;
        break;
      default:
        break;
    }
  }

  Future<void> stop() {
    final active = _stopOperation;
    if (active != null) return active;
    final operation = _stopInternal();
    _stopOperation = operation;
    return operation.whenComplete(() => _stopOperation = null);
  }

  Future<void> _stopInternal() async {
    if (_stopping) return;
    _stopping = true;
    try {
      final isolate = _isolate;
      final exited = _exited;
      if (isolate != null && exited != null && !exited.isCompleted) {
        final commands = _commands;
        if (commands != null) commands.send('stop');
        try {
          await exited.future.timeout(const Duration(seconds: 3));
        } on TimeoutException {
          // A worker that does not acknowledge graceful shutdown is killed.
          // Crucially, its owner must still observe the onExit event before
          // releasing the model-store lease and allowing an import to replace
          // files that a native loader may have opened.
          isolate.kill(priority: Isolate.immediate);
          try {
            await exited.future.timeout(const Duration(seconds: 3));
          } on TimeoutException {
            throw StateError(
              'KWS isolate exit could not be confirmed after force-kill. '
              'The model pack remains leased; retry shutdown before importing another pack.',
            );
          }
        }
      }

      if (isolate != null && !(exited?.isCompleted ?? false)) {
        throw StateError('KWS isolate exit was not confirmed; model files remain leased.');
      }

      _commands = null;
      _isolate = null;
      _pendingFrames = 0;
      _outstandingSequences.clear();
      await _eventSubscription?.cancel();
      _eventSubscription = null;
      _events?.close();
      _events = null;
      _ready = null;
      _exited = null;
    } finally {
      // A timed-out isolate remains referenced and can be awaited again on a
      // later stop/dispose attempt. Do not discard its exit port or model lease.
      _stopping = false;
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    await stop();
    _disposed = true;
    await _detections.close();
  }
}

/// Top-level entrypoint required by Isolate.spawn.
Future<void> sherpaKwsWorkerMain(Map<String, Object?> args) async {
  final events = args['events'] as SendPort;
  final commands = ReceivePort();
  sherpa.KeywordSpotter? spotter;
  sherpa.OnlineStream? stream;
  try {
    // FFI binding state is isolate-local. Initialize before constructing native objects.
    await sherpa.initBindingsAsync();
    final model = sherpa.OnlineModelConfig(
      transducer: sherpa.OnlineTransducerModelConfig(
        encoder: args['encoder']! as String,
        decoder: args['decoder']! as String,
        joiner: args['joiner']! as String,
      ),
      tokens: args['tokens']! as String,
      numThreads: 1,
      provider: 'cpu',
      debug: false,
      modelType: 'zipformer2',
    );
    final keywordsScore = (args['keywordsScore'] as num?)?.toDouble() ?? 1.8;
    final keywordsThreshold = (args['keywordsThreshold'] as num?)?.toDouble() ?? 0.14;
    final maxActivePaths = (args['maxActivePaths'] as num?)?.toInt() ?? 6;
    spotter = sherpa.KeywordSpotter(
      sherpa.KeywordSpotterConfig(
        feat: const sherpa.FeatureConfig(sampleRate: 16000, featureDim: 80),
        model: model,
        maxActivePaths: maxActivePaths,
        numTrailingBlanks: 1,
        keywordsScore: keywordsScore,
        keywordsThreshold: keywordsThreshold,
        keywordsFile: args['keywords']! as String,
      ),
    );
    final stopOnWake = args['stopOnWake'] != false;
    var framesProcessedByKws = 0;
    var wakeHits = 0;
    stream = spotter.createStream();
    events.send({'type': 'ready', 'commandPort': commands.sendPort});

    await for (final message in commands) {
      if (message == 'stop') break;
      if (message is! Map || message['type'] != 'audio') continue;
      final sequence = message['sequence'];
      final samples = message['samples'];
      if (sequence is! int || samples is! Float32List || samples.isEmpty) {
        events.send({'type': 'error', 'message': 'KWS worker received a malformed audio frame.'});
        break;
      }
      try {
        var wakeDetected = false;
        stream.acceptWaveform(samples: samples, sampleRate: 16000);
        while (spotter.isReady(stream)) {
          spotter.decode(stream);
          // Read/reset immediately after each decode. The upstream Dart sample
          // does this inside the decode loop; checking only after the loop can
          // miss a keyword if a subsequent decode updates the stream result.
          final keyword = spotter.getResult(stream).keyword.trim();
          if (keyword.isNotEmpty) {
            spotter.reset(stream);
            wakeHits++;
            events.send({'type': 'wake', 'keyword': keyword, 'wakeHits': wakeHits});
            wakeDetected = true;
            break;
          }
        }
        framesProcessedByKws++;
        events.send({'type': 'ack', 'sequence': sequence, 'processed': framesProcessedByKws});
        // For diagnostic tests, close immediately at the first wake hit.
        // Continuous assistant mode keeps the lightweight KWS worker alive
        // across turns while the main isolate captures/processes the command.
        if (wakeDetected && stopOnWake) break;
      } catch (error, stack) {
        events.send({'type': 'error', 'message': '$error\n$stack'});
        break;
      }
    }
    events.send({'type': 'stopped'});
  } catch (error, stack) {
    events.send({'type': 'error', 'message': '$error\n$stack'});
  } finally {
    try {
      stream?.free();
    } catch (_) {}
    try {
      spotter?.free();
    } catch (_) {}
    commands.close();
  }
}
