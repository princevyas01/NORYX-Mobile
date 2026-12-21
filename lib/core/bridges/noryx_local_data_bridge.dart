import 'package:flutter/services.dart';

class NoryxNote {
  const NoryxNote({
    required this.id,
    required this.title,
    required this.body,
    required this.createdAt,
    required this.updatedAt,
    required this.revision,
  });

  final String id;
  final String title;
  final String body;
  final int createdAt;
  final int updatedAt;
  final int revision;

  factory NoryxNote.fromMap(Map<Object?, Object?> map) => NoryxNote(
        id: map['id'] as String,
        title: map['title'] as String,
        body: map['body'] as String,
        createdAt: (map['createdAt'] as num).toInt(),
        updatedAt: (map['updatedAt'] as num).toInt(),
        revision: (map['revision'] as num).toInt(),
      );
}

class NoryxReminder {
  const NoryxReminder({
    required this.id,
    required this.title,
    required this.details,
    required this.dueAtEpochMs,
    required this.recurrenceIntervalMs,
    required this.exactRequested,
    required this.completed,
    required this.scheduleRevision,
    required this.createdAtEpochMs,
    this.precision,
  });

  final String id;
  final String title;
  final String details;
  final int dueAtEpochMs;
  final int recurrenceIntervalMs;
  final bool exactRequested;
  final bool completed;
  final int scheduleRevision;
  final int createdAtEpochMs;
  final String? precision;

  factory NoryxReminder.fromMap(Map<Object?, Object?> map) => NoryxReminder(
        id: map['id'] as String,
        title: map['title'] as String,
        details: map['details'] as String? ?? '',
        dueAtEpochMs: (map['dueAtEpochMs'] as num).toInt(),
        recurrenceIntervalMs: (map['recurrenceIntervalMs'] as num).toInt(),
        exactRequested: map['exactRequested'] as bool? ?? false,
        completed: map['completed'] as bool? ?? false,
        scheduleRevision: (map['scheduleRevision'] as num).toInt(),
        createdAtEpochMs: (map['createdAtEpochMs'] as num).toInt(),
        precision: map['precision'] as String?,
      );
}

class NoryxDocumentGrant {
  const NoryxDocumentGrant({
    required this.uri,
    required this.displayName,
    required this.mimeType,
    required this.persistedAtEpochMs,
    this.sizeBytes,
  });

  final String uri;
  final String displayName;
  final String mimeType;
  final int persistedAtEpochMs;
  final int? sizeBytes;

  factory NoryxDocumentGrant.fromMap(Map<Object?, Object?> map) =>
      NoryxDocumentGrant(
        uri: map['uri'] as String,
        displayName: map['displayName'] as String,
        mimeType: map['mimeType'] as String,
        sizeBytes: (map['sizeBytes'] as num?)?.toInt(),
        persistedAtEpochMs: (map['persistedAtEpochMs'] as num).toInt(),
      );
}

/// Typed Flutter facade for the native offline database and SAF document APIs.
class NoryxLocalDataBridge {
  NoryxLocalDataBridge._();

  static final NoryxLocalDataBridge instance = NoryxLocalDataBridge._();
  static const MethodChannel _channel =
      MethodChannel('com.noryx.mobile/local_data');

  Future<NoryxNote> createNote(String title, String body) async {
    final map = await _map('notes.create', {'title': title, 'body': body});
    return NoryxNote.fromMap(map);
  }

  Future<NoryxNote> updateNote(NoryxNote note, String title, String body) async {
    final map = await _map('notes.update', {
      'id': note.id,
      'title': title,
      'body': body,
      'expectedRevision': note.revision,
    });
    return NoryxNote.fromMap(map);
  }

  Future<bool> deleteNote(String id) async {
    final result = await _map('notes.delete', {'id': id});
    return result['deleted'] == true;
  }

  Future<List<NoryxNote>> listNotes() async {
    final rows =
        await _channel.invokeListMethod<Object?>('notes.list', {'limit': 100}) ??
            const [];
    return rows
        .map((row) => NoryxNote.fromMap(row! as Map<Object?, Object?>))
        .toList(growable: false);
  }

  Future<List<NoryxNote>> searchNotes(String query) async {
    final rows = await _channel.invokeListMethod<Object?>(
          'notes.search',
          {'query': query, 'limit': 100},
        ) ??
        const [];
    return rows
        .map((row) => NoryxNote.fromMap(row! as Map<Object?, Object?>))
        .toList(growable: false);
  }

  Future<NoryxReminder> createReminder({
    required String title,
    required String details,
    required DateTime dueAt,
    Duration recurrence = Duration.zero,
    bool exactRequested = false,
  }) async {
    final map = await _map('reminders.create', {
      'title': title,
      'details': details,
      'dueAtEpochMs': dueAt.millisecondsSinceEpoch,
      'recurrenceIntervalMs': recurrence.inMilliseconds,
      'exactRequested': exactRequested,
    });
    return NoryxReminder.fromMap(map);
  }

  Future<NoryxReminder> updateReminder(
    NoryxReminder reminder, {
    required String title,
    required String details,
    required DateTime dueAt,
    Duration recurrence = Duration.zero,
    bool exactRequested = false,
  }) async {
    final map = await _map('reminders.update', {
      'id': reminder.id,
      'expectedRevision': reminder.scheduleRevision,
      'title': title,
      'details': details,
      'dueAtEpochMs': dueAt.millisecondsSinceEpoch,
      'recurrenceIntervalMs': recurrence.inMilliseconds,
      'exactRequested': exactRequested,
    });
    return NoryxReminder.fromMap(map);
  }

  Future<List<NoryxReminder>> reminders() async {
    final rows =
        await _channel.invokeListMethod<Object?>('reminders.list') ?? const [];
    return rows
        .map((row) => NoryxReminder.fromMap(row! as Map<Object?, Object?>))
        .toList(growable: false);
  }

  Future<bool> completeReminder(NoryxReminder reminder) async {
    final result = await _map('reminders.complete', {
      'id': reminder.id,
      'expectedRevision': reminder.scheduleRevision,
    });
    return result['completed'] == true;
  }

  Future<bool> deleteReminder(NoryxReminder reminder) async {
    final result = await _map('reminders.delete', {
      'id': reminder.id,
      'expectedRevision': reminder.scheduleRevision,
    });
    return result['deleted'] == true;
  }

  Future<NoryxDocumentGrant?> pickDocument() async {
    final map = await _channel.invokeMapMethod<Object?, Object?>('documents.pick');
    if (map == null) return null;
    return NoryxDocumentGrant.fromMap(map);
  }

  Future<List<NoryxDocumentGrant>> documents() async {
    final rows =
        await _channel.invokeListMethod<Object?>('documents.list') ?? const [];
    return rows
        .map((row) =>
            NoryxDocumentGrant.fromMap(row! as Map<Object?, Object?>))
        .toList(growable: false);
  }

  Future<String> textPreview(NoryxDocumentGrant document) async {
    final map = await _map('documents.textPreview', {'uri': document.uri});
    return map['text'] as String? ?? '';
  }

  Future<bool> removeDocument(NoryxDocumentGrant document) async {
    final map = await _map('documents.remove', {'uri': document.uri});
    return map['removed'] == true;
  }

  Future<Map<Object?, Object?>> _map(
    String method, [
    Map<String, Object?> arguments = const {},
  ]) async {
    final result =
        await _channel.invokeMapMethod<Object?, Object?>(method, arguments);
    if (result == null) {
      throw PlatformException(
        code: 'EMPTY_NATIVE_RESULT',
        message: '$method returned no result',
      );
    }
    return result;
  }
}
