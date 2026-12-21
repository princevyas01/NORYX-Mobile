import 'package:flutter/services.dart';

class NoryxGmailMessageSummary {
  const NoryxGmailMessageSummary({
    required this.id,
    required this.threadId,
    required this.snippet,
  });

  final String id;
  final String threadId;
  final String snippet;

  factory NoryxGmailMessageSummary.fromMap(Map<Object?, Object?> map) {
    return NoryxGmailMessageSummary(
      id: map['id'] as String? ?? '',
      threadId: map['threadId'] as String? ?? '',
      snippet: map['snippet'] as String? ?? '',
    );
  }
}

class NoryxGmailMessage {
  const NoryxGmailMessage({
    required this.id,
    required this.threadId,
    required this.from,
    required this.to,
    required this.subject,
    required this.date,
    required this.plainTextBody,
    required this.labels,
  });

  final String id;
  final String threadId;
  final String from;
  final String to;
  final String subject;
  final String date;
  final String plainTextBody;
  final List<String> labels;

  factory NoryxGmailMessage.fromMap(Map<Object?, Object?> map) {
    return NoryxGmailMessage(
      id: map['id'] as String? ?? '',
      threadId: map['threadId'] as String? ?? '',
      from: map['from'] as String? ?? '',
      to: map['to'] as String? ?? '',
      subject: map['subject'] as String? ?? '',
      date: map['date'] as String? ?? '',
      plainTextBody: map['plainTextBody'] as String? ?? '',
      labels: (map['labels'] as List<Object?>? ?? const [])
          .whereType<String>()
          .toList(growable: false),
    );
  }
}

class NoryxGmailDraft {
  const NoryxGmailDraft({
    required this.draftId,
    required this.messageId,
  });

  final String draftId;
  final String messageId;

  factory NoryxGmailDraft.fromMap(Map<Object?, Object?> map) {
    return NoryxGmailDraft(
      draftId: map['draftId'] as String? ?? '',
      messageId: map['messageId'] as String? ?? '',
    );
  }
}

/// Android Google Identity AuthorizationClient bridge.
///
/// This interface never exposes access tokens or a direct send operation.
/// Sending must be initiated by the M016 native authorization route.
class NoryxGmailBridge {
  NoryxGmailBridge._();

  static final NoryxGmailBridge instance = NoryxGmailBridge._();

  static const MethodChannel _channel =
      MethodChannel('com.noryx.mobile/gmail');

  Future<Map<Object?, Object?>> status() async {
    final result =
        await _channel.invokeMapMethod<Object?, Object?>('status');
    return result ?? const {};
  }

  /// Requests read-only Gmail scopes from a visible screen.
  Future<Map<Object?, Object?>> connectRead() =>
      _connect('read');

  /// Requests both read and compose scopes. Gmail's compose scope is restricted.
  Future<Map<Object?, Object?>> connectCompose() =>
      _connect('compose');

  Future<Map<Object?, Object?>> _connect(String accessLevel) async {
    final result = await _channel.invokeMapMethod<Object?, Object?>(
      'connect',
      {'accessLevel': accessLevel},
    );
    if (result == null || result['authorized'] != true) {
      throw PlatformException(
        code: 'GMAIL_AUTHORIZATION_FAILED',
        message: 'Google did not confirm the requested Gmail permissions.',
      );
    }
    return result;
  }

  Future<void> disconnect() =>
      _channel.invokeMethod<void>('disconnect');

  Future<List<NoryxGmailMessageSummary>> searchMessages(
    String query, {
    int maxResults = 25,
  }) async {
    final rows = await _channel.invokeListMethod<Object?>(
          'searchMessages',
          {'query': query, 'maxResults': maxResults},
        ) ??
        const [];
    return rows
        .whereType<Map>()
        .map(
          (row) => NoryxGmailMessageSummary.fromMap(
            Map<Object?, Object?>.from(row),
          ),
        )
        .toList(growable: false);
  }

  Future<NoryxGmailMessage> getMessage(String messageId) async {
    final result = await _channel.invokeMapMethod<Object?, Object?>(
      'getMessage',
      {'messageId': messageId},
    );
    if (result == null) {
      throw PlatformException(
        code: 'GMAIL_EMPTY_MESSAGE',
        message: 'Gmail returned no message data.',
      );
    }
    return NoryxGmailMessage.fromMap(result);
  }

  Future<NoryxGmailDraft> createDraft({
    required String to,
    required String subject,
    required String body,
  }) async {
    final result = await _channel.invokeMapMethod<Object?, Object?>(
      'createDraft',
      {'to': to, 'subject': subject, 'body': body},
    );
    if (result == null) {
      throw PlatformException(
        code: 'GMAIL_DRAFT_FAILED',
        message: 'Gmail returned no draft result.',
      );
    }
    return NoryxGmailDraft.fromMap(result);
  }
}
