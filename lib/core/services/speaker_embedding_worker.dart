import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// Runs speaker embedding extraction off the Flutter UI isolate.
/// The ONNX model is loaded once for a guided enrollment session and all native
/// handles are created, used, and released inside the worker isolate.
class SpeakerEmbeddingWorker {
  ReceivePort? _events;
  StreamSubscription<Object?>? _eventSubscription;
  Isolate? _isolate;
  SendPort? _commands;
  Completer<void>? _ready;
  Completer<void>? _exited;
  Completer<Float32List>? _activeResult;
  Future<void>? _stopOperation;
  int _nextSequence = 0;
  bool _stopping = false;
  bool _disposed = false;
  int? embeddingDimension;

  bool get isRunning => _isolate != null && _commands != null && !_stopping && !_disposed;

  Future<void> start(String modelPath) async {
    if (_disposed) throw StateError('Speaker embedding worker has been disposed.');
    if (_isolate != null) throw StateError('Speaker embedding worker is already running.');
    if (modelPath.trim().isEmpty) throw ArgumentError.value(modelPath, 'modelPath');
    _ready = Completer<void>();
    _exited = Completer<void>();
    _events = ReceivePort();
    _eventSubscription = _events!.listen(_handleMessage);
    try {
      _isolate = await Isolate.spawn<Map<String, Object?>>(
        speakerEmbeddingWorkerMain,
        {'events': _events!.sendPort, 'model': modelPath},
        onError: _events!.sendPort,
        onExit: _events!.sendPort,
        debugName: 'NORYX-Speaker-Embedding',
      );
      await _ready!.future.timeout(const Duration(seconds: 30));
    } catch (_) {
      await stop();
      rethrow;
    }
  }

  Future<Float32List> compute(Float32List samples) async {
    if (!isRunning || _commands == null) throw StateError('Speaker embedding worker is not running.');
    if (samples.length < 16000 * 3 || samples.length > 16000 * 8) {
      throw ArgumentError('Speaker verification utterances must contain 3 to 8 seconds of 16 kHz audio.');
    }
    if (_activeResult != null) throw StateError('Speaker embedding requests are serialized.');
    final result = Completer<Float32List>();
    _activeResult = result;
    final sequence = _nextSequence++;
    try {
      _commands!.send({'type': 'compute', 'sequence': sequence, 'samples': samples});
      return await result.future.timeout(const Duration(seconds: 20));
    } finally {
      if (identical(_activeResult, result)) _activeResult = null;
    }
  }

  void _handleMessage(Object? message) {
    if (message == null) {
      if (!(_exited?.isCompleted ?? true)) _exited!.complete();
      if (!_stopping) {
        final active = _activeResult;
        if (active != null && !active.isCompleted) {
          active.completeError(StateError('Speaker embedding worker exited unexpectedly.'));
        }
        if (!(_ready?.isCompleted ?? true)) {
          _ready!.completeError(StateError('Speaker embedding worker exited before initialization.'));
        }
      }
      return;
    }
    if (message is List && message.length >= 2) {
      final error = StateError('Speaker embedding isolate failed: ${message.join(' ')}');
      final active = _activeResult;
      if (active != null && !active.isCompleted) active.completeError(error);
      if (!(_ready?.isCompleted ?? true)) _ready!.completeError(error);
      return;
    }
    if (message is! Map) return;
    switch (message['type']) {
      case 'ready':
        final dim = message['dim'];
        final port = message['commandPort'];
        if (dim is! int || dim <= 0 || dim > 2048 || port is! SendPort) {
          if (!(_ready?.isCompleted ?? true)) {
            _ready!.completeError(StateError('Speaker model returned an invalid embedding dimension or command port.'));
          }
          return;
        }
        embeddingDimension = dim;
        _commands = port;
        if (!(_ready?.isCompleted ?? true)) _ready!.complete();
        break;
      case 'result':
        final sequence = message['sequence'];
        final embedding = message['embedding'];
        final active = _activeResult;
        if (active == null || active.isCompleted || sequence != _nextSequence - 1 || embedding is! Float32List) {
          if (active != null && !active.isCompleted) {
            active.completeError(StateError('Speaker embedding worker returned an invalid result envelope.'));
          }
          break;
        }
        if (embeddingDimension != embedding.length) {
          active.completeError(StateError('Speaker embedding dimension changed during this session.'));
        } else {
          active.complete(embedding);
        }
        break;
      case 'error':
        final error = StateError('${message['message'] ?? 'Speaker model extraction failed.'}');
        final active = _activeResult;
        if (active != null && !active.isCompleted) {
          active.completeError(error);
        } else if (!(_ready?.isCompleted ?? true)) {
          _ready!.completeError(error);
        }
        break;
      case 'stopped':
        _commands = null;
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
        _commands?.send('stop');
        try {
          await exited.future.timeout(const Duration(seconds: 3));
        } on TimeoutException {
          isolate.kill(priority: Isolate.immediate);
          try {
            await exited.future.timeout(const Duration(seconds: 3));
          } on TimeoutException {
            throw StateError('Speaker embedding isolate exit could not be confirmed; keep the model leased and retry Stop.');
          }
        }
      }
      if (isolate != null && !(exited?.isCompleted ?? false)) {
        throw StateError('Speaker embedding isolate exit was not confirmed.');
      }
      final active = _activeResult;
      if (active != null && !active.isCompleted) {
        active.completeError(StateError('Speaker embedding worker stopped before completing the request.'));
      }
      _activeResult = null;
      _commands = null;
      _isolate = null;
      await _eventSubscription?.cancel();
      _eventSubscription = null;
      _events?.close();
      _events = null;
      _ready = null;
      _exited = null;
      embeddingDimension = null;
    } finally {
      _stopping = false;
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    await stop();
    _disposed = true;
  }
}

Future<void> speakerEmbeddingWorkerMain(Map<String, Object?> args) async {
  final events = args['events'] as SendPort;
  final commands = ReceivePort();
  sherpa.SpeakerEmbeddingExtractor? extractor;
  try {
    await sherpa.initBindingsAsync();
    extractor = sherpa.SpeakerEmbeddingExtractor(
      config: sherpa.SpeakerEmbeddingExtractorConfig(
        model: args['model']! as String,
        numThreads: 1,
        debug: false,
        provider: 'cpu',
      ),
    );
    events.send({'type': 'ready', 'dim': extractor.dim, 'commandPort': commands.sendPort});
    await for (final message in commands) {
      if (message == 'stop') break;
      if (message is! Map || message['type'] != 'compute') continue;
      final sequence = message['sequence'];
      final samples = message['samples'];
      if (sequence is! int || samples is! Float32List || samples.length < 16000 * 3 || samples.length > 16000 * 8) {
        events.send({'type': 'error', 'message': 'Speaker embedding request has invalid audio or sequence metadata.'});
        continue;
      }
      sherpa.OnlineStream? stream;
      try {
        stream = extractor.createStream();
        stream.acceptWaveform(samples: samples, sampleRate: 16000);
        stream.inputFinished();
        if (!extractor.isReady(stream)) {
          throw StateError('Speaker model rejected the utterance length; record a clear 3 to 8 second sample.');
        }
        final embedding = extractor.compute(stream);
        if (embedding.length != extractor.dim || embedding.isEmpty) {
          throw StateError('Speaker model returned an invalid embedding dimension.');
        }
        events.send({'type': 'result', 'sequence': sequence, 'embedding': embedding});
      } catch (error, stack) {
        events.send({'type': 'error', 'message': '$error\n$stack'});
      } finally {
        try { stream?.free(); } catch (_) {}
      }
    }
  } catch (error, stack) {
    events.send({'type': 'error', 'message': '$error\n$stack'});
  } finally {
    try { extractor?.free(); } catch (_) {}
    commands.close();
    events.send({'type': 'stopped'});
  }
}
