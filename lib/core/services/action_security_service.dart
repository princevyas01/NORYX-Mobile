import 'dart:math';

import '../models/noryx_state.dart';

/// Describes where a requested action originated.
///
/// Only interactive UI calls are enabled in this milestone. Voice commands stay
/// blocked until a real owner-authentication session exists; models and
/// background schedulers never receive implicit device-control authority.
enum ActionPrincipal {
  interactiveUi,
  verifiedVoiceSession,
  languageModel,
  backgroundAutomation,
  externalIntegration,
}

enum ActionCapability {
  launchAllowlistedApp,
  readDeviceDiagnostics,
  readAccessibleScreen,
  createLocalNote,
  searchLocalNotes,
  openAndroidSettings,
  requestPhoneDialer,
  sendMessage,
  sendEmail,
  payment,
  deleteUserData,
  changeSecuritySettings,
}

class ActionSecurityException implements Exception {
  const ActionSecurityException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// A short-lived, in-memory challenge issued only after contact resolution.
/// The UI cannot change the candidate list or extend the expiry.
final class PendingCallConfirmation {
  PendingCallConfirmation._({
    required this.id,
    required this.query,
    required this.expiresAt,
    required this.contacts,
  });

  final String id;
  final String query;
  final DateTime expiresAt;
  final List<ContactMatch> contacts;
}

class _PendingCallState {
  const _PendingCallState({
    required this.query,
    required this.expiresAt,
    required this.contacts,
  });

  final String query;
  final DateTime expiresAt;
  final List<ContactMatch> contacts;
}

/// Central source/capability gate and one-use confirmation registry.
///
/// This is an application-layer policy boundary, not an Android sandbox.
/// Keep the Android bridge private to trusted services and never expose native
/// actions as LLM tools. A future voice principal must carry a separately
/// validated owner-authentication session; this enum value alone is not proof.
class ActionSecurityService {
  ActionSecurityService({DateTime Function()? clock, Random? random})
      : _clock = clock ?? DateTime.now,
        _random = random ?? Random.secure();

  static const Duration confirmationLifetime = Duration(minutes: 2);
  static const int maximumPendingCallConfirmations = 16;
  static const int maximumCallCandidates = 20;
  static const int maximumQueryCharacters = 160;
  static const int maximumContactNameCharacters = 100;
  static const int maximumRawContactNameCharacters = 160;

  // Explicit capability allowlist: adding a new enum value never grants it
  // UI authority by accident. Review and test each capability before adding it.
  static const Set<ActionCapability> _uiAllowedCapabilities = {
    ActionCapability.launchAllowlistedApp,
    ActionCapability.readDeviceDiagnostics,
    ActionCapability.readAccessibleScreen,
    ActionCapability.createLocalNote,
    ActionCapability.searchLocalNotes,
    ActionCapability.openAndroidSettings,
    ActionCapability.requestPhoneDialer,
  };

  final DateTime Function() _clock;
  final Random _random;
  final Map<String, _PendingCallState> _pendingCalls = {};

  int get pendingCallCount {
    _removeExpired();
    return _pendingCalls.length;
  }

  /// Current policy is deliberately UI-only. The other principals are denied
  /// even when a future capability has been declared but not implemented.
  void requireAllowed({
    required ActionPrincipal principal,
    required ActionCapability capability,
  }) {
    if (principal != ActionPrincipal.interactiveUi) {
      throw ActionSecurityException(
        'Action denied: ${principal.name} has no device-action authority for ${capability.name}.',
      );
    }
    if (!_uiAllowedCapabilities.contains(capability)) {
      throw ActionSecurityException(
        'Action denied: ${capability.name} is not in the implemented UI capability allowlist.',
      );
    }
  }

  PendingCallConfirmation createCallConfirmation({
    required ActionPrincipal principal,
    required String query,
    required List<ContactMatch> candidates,
  }) {
    requireAllowed(
      principal: principal,
      capability: ActionCapability.requestPhoneDialer,
    );
    final safeQuery = query.trim();
    if (safeQuery.isEmpty || safeQuery.length > maximumQueryCharacters) {
      throw const ActionSecurityException(
        'Call confirmation request has an empty or oversized search query.',
      );
    }
    if (candidates.isEmpty || candidates.length > maximumCallCandidates) {
      throw const ActionSecurityException(
        'Call confirmation request has an invalid candidate count.',
      );
    }

    final safeCandidates = <ContactMatch>[];
    for (final candidate in candidates) {
      final safe = _validateCandidate(candidate);
      if (safeCandidates.any((existing) =>
          existing.id == safe.id && existing.number == safe.number)) {
        continue;
      }
      safeCandidates.add(safe);
    }
    if (safeCandidates.isEmpty) {
      throw const ActionSecurityException(
        'No valid phone number was returned. NORYX will not guess or dial an invalid contact.',
      );
    }

    _removeExpired();
    if (_pendingCalls.length >= maximumPendingCallConfirmations) {
      throw const ActionSecurityException(
        'Too many pending call confirmations. Cancel an existing request and retry.',
      );
    }

    final createdAt = _clock();
    final expiresAt = createdAt.add(confirmationLifetime);
    final requestId = _createRequestId();
    final snapshot = List<ContactMatch>.unmodifiable(safeCandidates);
    _pendingCalls[requestId] = _PendingCallState(
      query: safeQuery,
      expiresAt: expiresAt,
      contacts: snapshot,
    );

    return PendingCallConfirmation._(
      id: requestId,
      query: safeQuery,
      expiresAt: expiresAt,
      contacts: snapshot,
    );
  }

  /// Consumes a challenge before the Android dialer handoff. A denied, stale,
  /// malformed or mismatched confirmation cannot be retried with the same ID.
  ContactMatch authorizeConfirmedCall({
    required ActionPrincipal principal,
    required PendingCallConfirmation request,
    required ContactMatch selected,
    required bool userConfirmed,
  }) {
    requireAllowed(
      principal: principal,
      capability: ActionCapability.requestPhoneDialer,
    );

    final pending = _pendingCalls.remove(request.id);
    if (pending == null) {
      throw const ActionSecurityException(
        'Call confirmation is missing, cancelled, expired or already consumed.',
      );
    }
    if (!userConfirmed) {
      throw const ActionSecurityException('Call cancelled by the user.');
    }
    if (!_clock().isBefore(pending.expiresAt) ||
        request.expiresAt != pending.expiresAt ||
        request.query != pending.query) {
      throw const ActionSecurityException(
        'Call confirmation expired or its request details changed. Resolve the contact again.',
      );
    }

    for (final candidate in pending.contacts) {
      if (candidate.id == selected.id &&
          candidate.name == selected.name &&
          candidate.number == selected.number) {
        return candidate;
      }
    }
    throw const ActionSecurityException(
      'Selected phone number was not one of the resolved candidates. No dialer was opened.',
    );
  }

  void cancelCallConfirmation({
    required ActionPrincipal principal,
    required PendingCallConfirmation request,
  }) {
    requireAllowed(
      principal: principal,
      capability: ActionCapability.requestPhoneDialer,
    );
    _pendingCalls.remove(request.id);
  }

  void _removeExpired() {
    final now = _clock();
    _pendingCalls.removeWhere((_, pending) => !now.isBefore(pending.expiresAt));
  }

  String _createRequestId() {
    // 128 bits from Random.secure(); IDs are only in-memory challenge handles.
    // Bound retries so a broken/injected random source cannot recurse forever.
    for (var attempt = 0; attempt < 8; attempt++) {
      final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
      final id = bytes
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
      if (!_pendingCalls.containsKey(id)) return id;
    }
    throw const ActionSecurityException(
      'Could not create a unique call confirmation token. No dialer was opened.',
    );
  }

  static ContactMatch _validateCandidate(ContactMatch candidate) {
    final id = candidate.id.trim();
    if (candidate.name.length > maximumRawContactNameCharacters) {
      throw const ActionSecurityException(
        'Contact lookup returned a name that is too long to display safely.',
      );
    }
    // Strip control and Unicode bidi-override/isolate characters before the
    // resolved identity is shown in the confirmation UI. Preserve ordinary
    // Unicode letters and collapse whitespace so contact data cannot inject
    // new lines or visually reorder the confirmed target.
    final name = candidate.name
        .replaceAll(
          RegExp(r'[\u0000-\u001F\u007F-\u009F\u202A-\u202E\u2066-\u2069]'),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final number = candidate.number.trim();
    if (!RegExp(r'^\+?[0-9][0-9\s().-]{5,}$').hasMatch(number)) {
      throw const ActionSecurityException(
        'Contact lookup returned an invalid name or telephone number.',
      );
    }
    final digits = number.replaceAll(RegExp(r'[^0-9]'), '');
    final normalized = number.startsWith('+') ? '+$digits' : digits;
    if (id.isEmpty ||
        name.isEmpty ||
        name.length > maximumContactNameCharacters ||
        !RegExp(r'^\+?[0-9]{6,15}$').hasMatch(normalized)) {
      throw const ActionSecurityException(
        'Contact lookup returned an invalid name or telephone number.',
      );
    }
    return ContactMatch(id: id, name: name, number: normalized);
  }
}
