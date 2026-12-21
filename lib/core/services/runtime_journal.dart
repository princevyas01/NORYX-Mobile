import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// App-private JSONL journal used for diagnostics and fail-closed action audit.
///
/// Appends and reads are serialized so concurrent actions cannot interleave
/// records or observe a partially written line. The active file is size-bounded
/// and one previous segment is retained. This is operational hardening, not a
/// tamper-proof or encrypted audit store.
class RuntimeJournal {
  RuntimeJournal._({
    required Future<Directory> Function() supportDirectoryProvider,
    required int maximumActiveLogBytes,
    required int maximumRecordBytes,
  })  : assert(maximumActiveLogBytes >= maximumRecordBytes),
        assert(maximumRecordBytes > 0),
        _supportDirectoryProvider = supportDirectoryProvider,
        _maximumActiveLogBytes = maximumActiveLogBytes,
        _maximumRecordBytes = maximumRecordBytes;

  static final instance = RuntimeJournal._(
    supportDirectoryProvider: getApplicationSupportDirectory,
    maximumActiveLogBytes: defaultMaximumActiveLogBytes,
    maximumRecordBytes: defaultMaximumRecordBytes,
  );

  /// A temporary-directory constructor for deterministic filesystem tests.
  RuntimeJournal.forTesting(
    Directory supportDirectory, {
    int maximumActiveLogBytes = defaultMaximumActiveLogBytes,
    int maximumRecordBytes = defaultMaximumRecordBytes,
  }) : this._(
          supportDirectoryProvider: () async => supportDirectory,
          maximumActiveLogBytes: maximumActiveLogBytes,
          maximumRecordBytes: maximumRecordBytes,
        );

  static const int defaultMaximumActiveLogBytes = 256 * 1024;
  static const int defaultMaximumRecordBytes = 8 * 1024;
  static const int maximumReadLines = 500;

  final Future<Directory> Function() _supportDirectoryProvider;
  final int _maximumActiveLogBytes;
  final int _maximumRecordBytes;

  Directory? _directory;
  File? _log;
  Future<void> _writeTail = Future<void>.value();

  Future<void> initialize() async {
    final support = await _supportDirectoryProvider();
    final directory = Directory('${support.path}/noryx');
    await directory.create(recursive: true);
    _directory = directory;
    _log = File('${directory.path}/runtime.jsonl');
    await record('startup', {'status': 'initialized'});
  }

  bool get isInitialized => _log != null;

  /// Best-effort event write for non-security diagnostics.
  ///
  /// A diagnostic must never turn a completed user operation into a failure.
  /// Security boundaries use [recordRequired] and receive all write errors.
  Future<void> record(String event, [Map<String, Object?> details = const {}]) async {
    if (_log == null) return;
    try {
      await _append(event, details);
    } catch (_) {
      // Non-security diagnostics are intentionally non-blocking.
    }
  }

  /// Mandatory write for authorization boundaries. An unavailable journal,
  /// oversized event, failed filesystem operation or invalid record blocks the
  /// caller because the returned future completes with an error.
  Future<void> recordRequired(
    String event, [Map<String, Object?> details = const {}]
  ) async {
    if (_log == null) {
      throw StateError('Runtime journal is not initialized; action is blocked.');
    }
    await _append(event, details);
  }

  Future<void> _append(String event, Map<String, Object?> details) {
    return _enqueue(() async {
      final log = _log;
      final directory = _directory;
      if (log == null || directory == null) {
        throw StateError('Runtime journal is not initialized; action is blocked.');
      }
      final normalizedEvent = event.trim();
      if (normalizedEvent.isEmpty || normalizedEvent.length > 80) {
        throw ArgumentError.value(event, 'event', 'must contain 1-80 characters');
      }
      final line = jsonEncode({
        'at': DateTime.now().toUtc().toIso8601String(),
        'event': normalizedEvent,
        'details': details,
      });
      final bytes = utf8.encode('$line\n');
      if (bytes.length > _maximumRecordBytes) {
        throw StateError(
          'Runtime journal record exceeds the ${_maximumRecordBytes}-byte limit.',
        );
      }

      var activeLog = log;
      final activeLength = await activeLog.exists() ? await activeLog.length() : 0;
      final needsSeparator = activeLength > 0 &&
          await _hasUnterminatedTail(activeLog, activeLength);
      final projectedLength = activeLength +
          (needsSeparator ? 1 : 0) +
          bytes.length;
      if (projectedLength > _maximumActiveLogBytes) {
        final previous = File('${directory.path}/runtime.previous.jsonl');
        if (activeLength > _maximumActiveLogBytes) {
          // Older application versions may have created an unbounded journal.
          // Preserve only its last complete, size-bounded records on migration.
          final tail = await _readBoundedTailBytes(activeLog, _maximumActiveLogBytes);
          final temporaryPrevious = File('${previous.path}.tmp');
          await temporaryPrevious.writeAsBytes(tail, flush: true);
          if (await previous.exists()) await previous.delete();
          await temporaryPrevious.rename(previous.path);
          await activeLog.delete();
        } else {
          // Delete only the older rotated segment. If this fails, preserve the
          // active log and fail closed rather than silently losing audit history.
          if (await previous.exists()) await previous.delete();
          await activeLog.rename(previous.path);
        }
        activeLog = File('${directory.path}/runtime.jsonl');
        _log = activeLog;
      } else if (needsSeparator) {
        // A process may have died during the previous append. Isolate that
        // incomplete final record so the next valid JSONL event is not merged.
        await activeLog.writeAsBytes([10], mode: FileMode.append, flush: true);
      }
      await activeLog.writeAsBytes(bytes, mode: FileMode.append, flush: true);
    });
  }

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final result = _writeTail.then<T>((_) => operation());
    // Keep the queue usable after a failed write, while returning the original
    // error to the caller that requested that write.
    _writeTail = result.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {},
    );
    return result;
  }

  Future<bool> _hasUnterminatedTail(File file, int length) async {
    if (length <= 0) return false;
    final handle = await file.open(mode: FileMode.read);
    try {
      await handle.setPosition(length - 1);
      return await handle.readByte() != 10;
    } finally {
      await handle.close();
    }
  }

  Future<List<int>> _readBoundedTailBytes(File file, int maximumBytes) async {
    if (!await file.exists()) return const [];
    final length = await file.length();
    if (length == 0) return const [];
    final offset = length > maximumBytes ? length - maximumBytes : 0;
    final handle = await file.open(mode: FileMode.read);
    late final List<int> bytes;
    late final bool offsetStartsAtRecordBoundary;
    try {
      if (offset > 0) {
        await handle.setPosition(offset - 1);
        // If the byte immediately before the retained window is LF, offset
        // already points to the first byte of a complete JSONL record.
        offsetStartsAtRecordBoundary = await handle.readByte() == 10;
      } else {
        offsetStartsAtRecordBoundary = true;
      }
      await handle.setPosition(offset);
      bytes = await handle.read((length - offset).toInt());
    } finally {
      await handle.close();
    }

    var complete = bytes;
    if (offset > 0 && !offsetStartsAtRecordBoundary) {
      final firstNewline = complete.indexOf(10);
      if (firstNewline < 0) return const [];
      complete = complete.sublist(firstNewline + 1);
    }
    if (complete.isNotEmpty && complete.last != 10) {
      final lastNewline = complete.lastIndexOf(10);
      if (lastNewline < 0) return const [];
      complete = complete.sublist(0, lastNewline + 1);
    }
    return complete;
  }

  Future<List<String>> _readRecentLines(File file, int maximumLines) async {
    final bytes = await _readBoundedTailBytes(file, _maximumActiveLogBytes);
    if (bytes.isEmpty) return const [];
    final text = utf8.decode(bytes);
    final lines = <String>[];
    for (final line in text.split('\n')) {
      if (line.isEmpty) continue;
      try {
        final value = jsonDecode(line);
        if (value is Map<String, dynamic> &&
            value['at'] is String &&
            value['event'] is String &&
            value['details'] is Map) {
          lines.add(line);
        }
      } on FormatException {
        // A crash may leave a partial final record. It is not a committed
        // authorization event and must not poison subsequent diagnostics.
      }
    }
    if (lines.length <= maximumLines) return lines;
    return lines.skip(lines.length - maximumLines).toList(growable: false);
  }

  Future<String> readRecent({int maxLines = 150}) {
    return _enqueue(() async {
      final directory = _directory;
      if (_log == null || directory == null) return '';
      final boundedLineCount = maxLines.clamp(1, maximumReadLines).toInt();
      final previous = File('${directory.path}/runtime.previous.jsonl');
      final segments = <String>[];
      segments.addAll(await _readRecentLines(previous, boundedLineCount));
      segments.addAll(await _readRecentLines(_log!, boundedLineCount));
      final start = segments.length > boundedLineCount
          ? segments.length - boundedLineCount
          : 0;
      return segments.skip(start).join('\n');
    });
  }

  Future<void> writeCheckpoint(Map<String, Object?> state) async {
    final directory = _directory;
    if (directory == null) return;
    final target = File('${directory.path}/runtime_checkpoint.json');
    final temp = File('${target.path}.tmp');
    final backup = File('${target.path}.bak');
    if (!await target.exists() && await backup.exists()) {
      await backup.rename(target.path);
    }
    await temp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(state),
      flush: true,
    );
    if (await backup.exists()) await backup.delete();
    if (await target.exists()) await target.rename(backup.path);
    try {
      await temp.rename(target.path);
      if (await backup.exists()) await backup.delete();
    } catch (_) {
      if (!await target.exists() && await backup.exists()) {
        await backup.rename(target.path);
      }
      rethrow;
    }
  }
}
