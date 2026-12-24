import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../storage/secure_store.dart';
import 'runtime_journal.dart';

class GeminiValidationConsent {
  GeminiValidationConsent({
    required this.requestId,
    required this.approvedAt,
  });

  final String requestId;
  final DateTime approvedAt;
}

class CloudConsentGrant {
  CloudConsentGrant({
    required this.taskId,
    required this.exactText,
    required this.reason,
    required this.approvedAt,
  });

  final String taskId;
  final String exactText;
  final String reason;
  final DateTime approvedAt;
}

/// App-wide replay protection for one-use Gemini consent grants.
///
/// All default [GeminiService] instances share this registry because settings
/// and chat screens may construct separate service objects. Tests can inject
/// an isolated registry to avoid cross-test state.
class GeminiConsentReplayRegistry {
  GeminiConsentReplayRegistry();

  static final GeminiConsentReplayRegistry shared =
      GeminiConsentReplayRegistry();

  static const int maximumRememberedConsentIds = 512;
  static const Duration consentLifetime = Duration(minutes: 2);
  static const Duration maximumFutureApprovalSkew = Duration(seconds: 5);

  final LinkedHashMap<String, DateTime> _consumedTaskIds =
      LinkedHashMap<String, DateTime>();

  void consume({
    required String taskId,
    required DateTime approvedAt,
    required DateTime now,
  }) {
    _consumedTaskIds.removeWhere(
      (_, expiresAt) => !now.isBefore(expiresAt),
    );
    if (_consumedTaskIds.containsKey(taskId)) {
      throw StateError(
        'This consent grant has already been used. Approve a new request.',
      );
    }
    if (_consumedTaskIds.length >= maximumRememberedConsentIds) {
      throw StateError(
        'The cloud-consent replay guard is at capacity. Wait for earlier grants to expire.',
      );
    }
    _consumedTaskIds[taskId] = approvedAt
        .add(consentLifetime)
        .add(maximumFutureApprovalSkew);
  }
}

class GeminiService {
  GeminiService({
    http.Client? client,
    GeminiCredentialStore? secureStore,
    RuntimeJournal? journal,
    DateTime Function()? clock,
    GeminiConsentReplayRegistry? replayRegistry,
  })  : _client = client ?? http.Client(),
        _secure = secureStore ?? SecureStore.instance,
        _journal = journal ?? RuntimeJournal.instance,
        _clock = clock ?? DateTime.now,
        _replayRegistry = replayRegistry ?? GeminiConsentReplayRegistry.shared;

  static final RegExp _modelIdPattern = RegExp(r'^[A-Za-z0-9._-]+$');
  static final RegExp _apiKeyHeaderPattern = RegExp(r'^[\x21-\x7E]{20,512}$');
  static final RegExp _consentTaskIdPattern =
      RegExp(r'^[A-Za-z0-9._:-]{1,128}$');
  static final RegExp _validationRequestIdPattern =
      RegExp(r'^[A-Za-z0-9._:-]{1,112}$');

  /// Hard privacy kill-switch: while continuous wake-word listening, voice
  /// capture, calling, or app-launch scripts are active, Gemini refuses to even
  /// read the stored API key from SecureStore or dispatch any network request.
  static int _privateScopeDepth = 0;
  static bool Function()? externalPrivacyLock;

  static bool get isPrivacyShutdownActive =>
      _privateScopeDepth > 0 || (externalPrivacyLock?.call() ?? false);

  static Future<T> runWithPrivacyLock<T>(Future<T> Function() action) async {
    _privateScopeDepth++;
    try {
      return await action();
    } finally {
      _privateScopeDepth = (_privateScopeDepth - 1).clamp(0, 1 << 20);
    }
  }

  void _requireGeminiPrivacyClear() {
    if (isPrivacyShutdownActive) {
      throw StateError(
        'Gemini API key is shut down while continuous listening, calling, or app actions are active. '
        'No credential was read and no network request was made.',
      );
    }
  }

  static const int maximumConsentPayloadBytes = 64 * 1024;
  static const int maximumConsentReasonCharacters = 240;
  static const int maximumApiKeyCharacters = 512;
  static const int maximumModelIdCharacters = 128;
  static const int maximumModelsResponseBytes = 256 * 1024;
  static const int maximumGenerationResponseBytes = 1024 * 1024;
  static const int maximumRememberedConsentIds =
      GeminiConsentReplayRegistry.maximumRememberedConsentIds;
  static const Duration consentLifetime =
      GeminiConsentReplayRegistry.consentLifetime;
  static const Duration maximumFutureApprovalSkew =
      GeminiConsentReplayRegistry.maximumFutureApprovalSkew;

  final http.Client _client;
  final GeminiCredentialStore _secure;
  final RuntimeJournal _journal;
  final DateTime Function() _clock;
  final GeminiConsentReplayRegistry _replayRegistry;

  void close() => _client.close();

  Future<void> saveKey(String key) async {
    final normalized = key.trim();
    if (normalized.length < 20 ||
        normalized.length > maximumApiKeyCharacters ||
        !_apiKeyHeaderPattern.hasMatch(normalized)) {
      throw ArgumentError(
        'The API key must be 20-$maximumApiKeyCharacters visible ASCII characters with no embedded whitespace.',
      );
    }
    await _secure.saveGeminiKey(normalized);
    try {
      await _journal.record(
        'gemini_key_saved',
        {'value': '[REDACTED]'},
      );
    } catch (_) {
      // Diagnostic failure must not misreport a successfully saved credential.
    }
  }

  Future<void> removeKey() async {
    // Close the cloud gate before touching credentials.
    await _secure.setGeminiEnabled(false);
    await _secure.deleteGeminiKey();
    await _secure.deleteGeminiModel();
    try {
      await _journal.record('gemini_key_removed');
    } catch (_) {
      // Credential removal is already committed; diagnostics are nonessential.
    }
  }

  Future<bool> hasKey() async =>
      (await _secure.readGeminiKey())?.isNotEmpty ?? false;

  Future<bool> isEnabled() => _secure.isGeminiEnabled();

  /// Enables the integration gate only. This is not permission to send task data.
  /// Each generation request still requires a fresh, task-specific consent grant.
  Future<void> setEnabled(bool enabled) async {
    await _secure.setGeminiEnabled(enabled);
    try {
      await _journal.record(
        'gemini_integration_${enabled ? 'enabled' : 'disabled'}',
      );
    } catch (_) {
      // Do not misreport a persisted privacy preference on journal failure.
    }
  }

  Future<String> selectedModel() => _secure.readGeminiModel();

  Future<List<String>> validateKeyAndListModels({
    required GeminiValidationConsent consent,
  }) async {
    final requestId = consent.requestId;
    if (!_validationRequestIdPattern.hasMatch(requestId)) {
      throw ArgumentError('A valid validation-consent ID is required.');
    }
    final now = _clock();
    final age = now.difference(consent.approvedAt);
    if (age > consentLifetime || age < -maximumFutureApprovalSkew) {
      throw StateError(
        'Gemini validation consent expired or has an invalid approval time.',
      );
    }
    // Validation sends the API key to a remote endpoint. It needs its own
    // explicit, fresh, single-use approval just like task generation.
    _replayRegistry.consume(
      taskId: 'validation:$requestId',
      approvedAt: consent.approvedAt,
      now: now,
    );

    _requireGeminiPrivacyClear();
    if (!await _secure.isGeminiEnabled()) {
      throw StateError(
        'Gemini integration is disabled. Enable it in Gemini settings before validating the key.',
      );
    }

    final key = await _secure.readGeminiKey();
    if (key == null || key.isEmpty) {
      throw StateError('No Gemini API key is saved.');
    }

    // Re-check immediately before network dispatch so a concurrent disable takes effect.
    _requireGeminiPrivacyClear();
    if (!await _secure.isGeminiEnabled()) {
      throw StateError(
        'Gemini integration was disabled. No network request was made.',
      );
    }

    final response = await _sendBounded(
      method: 'GET',
      uri: Uri.https('generativelanguage.googleapis.com', '/v1beta/models'),
      headers: {'x-goog-api-key': key},
      timeout: const Duration(seconds: 20),
      maximumSuccessBytes: maximumModelsResponseBytes,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('Gemini validation failed (${response.statusCode}).');
    }

    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    return (decoded['models'] as List? ?? const [])
        .whereType<Map>()
        .where(
          (model) =>
              (model['supportedGenerationMethods'] as List? ?? const [])
                  .contains('generateContent'),
        )
        .map((model) => '${model['name']}'.replaceFirst('models/', ''))
        .toList();
  }

  Future<void> setModel(String model) async {
    final value = model.trim();
    if (value.isEmpty ||
        value.length > maximumModelIdCharacters ||
        !_modelIdPattern.hasMatch(value)) {
      throw ArgumentError(
        'Choose a valid model ID from the verified model list.',
      );
    }
    await _secure.saveGeminiModel(value);
  }

  Future<String> generate({required CloudConsentGrant consent}) async {
    final taskId = consent.taskId;
    final exactText = consent.exactText;
    final reason = consent.reason;
    if (!_consentTaskIdPattern.hasMatch(taskId)) {
      throw ArgumentError('A valid task-scoped consent ID is required.');
    }
    if (exactText.trim().isEmpty ||
        exactText.length > maximumConsentPayloadBytes ||
        utf8.encode(exactText).length > maximumConsentPayloadBytes) {
      throw ArgumentError(
        'The consented text must be non-empty and no larger than '
        '$maximumConsentPayloadBytes UTF-8 bytes.',
      );
    }
    if (reason.trim().isEmpty ||
        reason.length > maximumConsentReasonCharacters) {
      throw ArgumentError(
        'The cloud-consent reason must contain 1-'
        '$maximumConsentReasonCharacters characters.',
      );
    }

    final now = _clock();
    final age = now.difference(consent.approvedAt);
    if (age > consentLifetime || age < -maximumFutureApprovalSkew) {
      throw StateError('Cloud consent expired or has an invalid approval time.');
    }

    _requireGeminiPrivacyClear();
    // All validation and replay consumption happen before the first await.
    // Expired IDs are pruned; a saturated registry blocks new requests rather
    // than evicting an ID that could still represent a valid consumed grant.
    _replayRegistry.consume(
      taskId: taskId,
      approvedAt: consent.approvedAt,
      now: now,
    );

    if (!await _secure.isGeminiEnabled()) {
      throw StateError(
        'Gemini integration is disabled. No network request was made.',
      );
    }

    _requireGeminiPrivacyClear();
    final key = await _secure.readGeminiKey();
    if (key == null || key.isEmpty) {
      throw StateError('Configure a Gemini API key first.');
    }

    final model = await _secure.readGeminiModel();
    if (model.isEmpty || !_modelIdPattern.hasMatch(model)) {
      throw StateError(
        'Validate the API key and select a valid available Gemini model first.',
      );
    }

    await _journal.record('gemini_request_approved', {
      'model': model,
      'textBytes': utf8.encode(exactText).length,
    });

    // Check again after asynchronous storage/journal work and immediately before dispatch.
    _requireGeminiPrivacyClear();
    if (!await _secure.isGeminiEnabled()) {
      throw StateError(
        'Gemini integration was disabled. No network request was made.',
      );
    }

    final uri = Uri.https(
      'generativelanguage.googleapis.com',
      '/v1beta/models/$model:generateContent',
    );
    final response = await _sendBounded(
      method: 'POST',
      uri: uri,
      headers: {
        'x-goog-api-key': key,
        'content-type': 'application/json',
      },
      body: jsonEncode({
        'contents': [
          {
            'role': 'user',
            'parts': [
              {'text': exactText},
            ],
          },
        ],
        'generationConfig': {
          'temperature': 0.4,
          'maxOutputTokens': 1024,
        },
      }),
      timeout: const Duration(seconds: 60),
      maximumSuccessBytes: maximumGenerationResponseBytes,
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      await _journal.record(
        'gemini_request_failed',
        {'status': response.statusCode},
      );
      throw StateError(
        'Gemini request failed (${response.statusCode}). No automatic retry or fallback was attempted.',
      );
    }

    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final candidates = decoded['candidates'] as List? ?? const [];
    if (candidates.isEmpty) {
      throw StateError('Gemini returned no candidates.');
    }

    final content = candidates.first['content'] as Map?;
    final parts = content?['parts'] as List? ?? const [];
    final text = parts
        .whereType<Map>()
        .map((part) => part['text']?.toString() ?? '')
        .join();
    if (text.trim().isEmpty) {
      throw StateError('Gemini returned an empty text response.');
    }

    await _journal.record(
      'gemini_request_succeeded',
      {'outputCharacters': text.length},
    );
    return text;
  }

  /// Sends a Gemini request with redirects disabled and a cancellable deadline.
  /// The timer covers both response headers and body consumption. On any
  /// timeout, stream failure or body-limit violation the abort signal is
  /// completed so IOClient can release the active request/connection. JSON
  /// decoding happens only after the response body has been fully received.
  Future<_BoundedGeminiResponse> _sendBounded({
    required String method,
    required Uri uri,
    required Map<String, String> headers,
    String? body,
    required Duration timeout,
    required int maximumSuccessBytes,
  }) async {
    final abort = Completer<void>();
    void abortOnce() {
      if (!abort.isCompleted) abort.complete();
    }

    final request = http.AbortableRequest(
      method,
      uri,
      abortTrigger: abort.future,
    )
      ..followRedirects = false
      ..headers.addAll(headers);
    if (body != null) request.body = body;

    final stopwatch = Stopwatch()..start();
    final deadline = Timer(timeout, abortOnce);
    try {
      final streamed = await _client
          .send(request)
          .timeout(_remaining(timeout, stopwatch));
      if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
        await _discardLimitedResponseBody(
          streamed,
          maximumBytes: 32 * 1024,
          timeout: _remaining(timeout, stopwatch),
        );
        return _BoundedGeminiResponse(streamed.statusCode, '');
      }

      final responseBody = await _readLimitedResponseBody(
        streamed,
        maximumBytes: maximumSuccessBytes,
        timeout: _remaining(timeout, stopwatch),
      );
      return _BoundedGeminiResponse(streamed.statusCode, responseBody);
    } catch (_) {
      abortOnce();
      rethrow;
    } finally {
      deadline.cancel();
    }
  }

  Duration _remaining(Duration total, Stopwatch stopwatch) {
    final remaining = total - stopwatch.elapsed;
    if (remaining <= Duration.zero) {
      throw TimeoutException('Gemini request exceeded its total deadline.');
    }
    return remaining;
  }

  /// Drains an error response without decoding or retaining its body.
  /// The body is never surfaced to the UI or persisted in local diagnostics.
  Future<void> _discardLimitedResponseBody(
    http.StreamedResponse response, {
    required int maximumBytes,
    required Duration timeout,
  }) async {
    if (response.contentLength != null &&
        response.contentLength! > maximumBytes) {
      await response.stream.listen((_) {}).cancel();
      throw StateError(
        'Gemini error response exceeded the $maximumBytes-byte drain limit.',
      );
    }

    final iterator = StreamIterator<List<int>>(response.stream);
    final stopwatch = Stopwatch()..start();
    var bytesRead = 0;
    try {
      while (true) {
        final remaining = timeout - stopwatch.elapsed;
        if (remaining <= Duration.zero) {
          throw TimeoutException('Gemini error response drain timed out.');
        }
        final hasNext = await iterator.moveNext().timeout(remaining);
        if (!hasNext) break;
        bytesRead += iterator.current.length;
        if (bytesRead > maximumBytes) {
          throw StateError(
            'Gemini error response exceeded the $maximumBytes-byte drain limit.',
          );
        }
      }
    } catch (_) {
      await iterator.cancel();
      rethrow;
    }
  }

  /// Reads an HTTP body with a strict byte ceiling and an overall deadline.
  /// This prevents a malformed or unexpectedly large response from being
  /// buffered without limit by the default `Response.fromStream` helpers.
  Future<String> _readLimitedResponseBody(
    http.StreamedResponse response, {
    required int maximumBytes,
    required Duration timeout,
  }) async {
    if (response.contentLength != null &&
        response.contentLength! > maximumBytes) {
      await response.stream.listen((_) {}).cancel();
      throw StateError(
        'Gemini response exceeded the $maximumBytes-byte response limit.',
      );
    }

    final iterator = StreamIterator<List<int>>(response.stream);
    final bytes = BytesBuilder(copy: false);
    final stopwatch = Stopwatch()..start();
    try {
      while (true) {
        final remaining = timeout - stopwatch.elapsed;
        if (remaining <= Duration.zero) {
          throw TimeoutException('Gemini response body timed out.');
        }
        final hasNext = await iterator.moveNext().timeout(remaining);
        if (!hasNext) break;
        final chunk = iterator.current;
        if (bytes.length + chunk.length > maximumBytes) {
          throw StateError(
            'Gemini response exceeded the $maximumBytes-byte response limit.',
          );
        }
        bytes.add(chunk);
      }
      return utf8.decode(bytes.takeBytes());
    } catch (_) {
      await iterator.cancel();
      rethrow;
    }
  }
}

class _BoundedGeminiResponse {
  const _BoundedGeminiResponse(this.statusCode, this.body);

  final int statusCode;
  final String body;
}
