import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';


class NoryxActionPermissionResult {
  const NoryxActionPermissionResult({
    required this.status,
    required this.feature,
  });

  final String status;
  final String feature;

  bool get granted => status == 'granted';
  bool get requiresRationale => status == 'needs_rationale';
  bool get requiresSettings => status == 'settings_required';
}

class NoryxPreparedAction {
  const NoryxPreparedAction({
    required this.actionId,
    required this.decision,
    required this.preview,
    required this.payloadSha256,
    required this.risk,
    required this.route,
    required this.explanation,
    required this.requiresDeviceAuthentication,
    required this.expiresAtElapsedRealtimeMs,
  });

  final String actionId;
  final String decision;
  final String preview;
  final String payloadSha256;
  final String risk;
  final String route;
  final String explanation;
  final bool requiresDeviceAuthentication;
  final int expiresAtElapsedRealtimeMs;

  factory NoryxPreparedAction.fromMap(Map<Object?, Object?> map) =>
      NoryxPreparedAction(
        actionId: map['actionId'] as String? ?? '',
        decision: map['decision'] as String? ?? 'DENIED',
        preview: map['preview'] as String? ?? '',
        payloadSha256: map['payloadSha256'] as String? ?? '',
        risk: map['risk'] as String? ?? 'UNKNOWN',
        route: map['route'] as String? ?? 'UNSUPPORTED',
        explanation: map['explanation'] as String? ?? '',
        requiresDeviceAuthentication:
            map['requiresDeviceAuthentication'] as bool? ?? false,
        expiresAtElapsedRealtimeMs:
            (map['expiresAtElapsedRealtimeMs'] as num?)?.toInt() ?? 0,
      );
}

class NoryxActionBridge {
  NoryxActionBridge._();
  static final NoryxActionBridge instance = NoryxActionBridge._();

  static const MethodChannel _channel =
      MethodChannel('com.noryx.mobile/actions');

  Future<NoryxPreparedAction> prepare({
    required String kind,
    required Map<String, Object?> payload,
    required String preview,
  }) async {
    final map = await _channel.invokeMapMethod<Object?, Object?>(
      'prepareAction',
      {
        'kind': kind,
        'payloadJson': _encodePayload(payload),
        'preview': preview,
      },
    );
    if (map == null) {
      throw PlatformException(
        code: 'EMPTY_ACTION_PLAN',
        message: 'Native action policy returned no plan',
      );
    }
    return NoryxPreparedAction.fromMap(map);
  }

  Future<Map<Object?, Object?>> confirm(
    NoryxPreparedAction action, {
    required bool confirmed,
  }) async {
    final map = await _channel.invokeMapMethod<Object?, Object?>(
      'confirmAction',
      {
        'actionId': action.actionId,
        'payloadSha256': action.payloadSha256,
        'confirmed': confirmed,
      },
    );
    return map ?? const {};
  }

  Future<void> cancel(NoryxPreparedAction action) =>
      _channel.invokeMethod<void>('cancelAction', {'actionId': action.actionId});

  /// Requests only the allowlisted permission for a user-selected feature.
  /// When [requiresRationale] is returned, show a feature-specific explanation
  /// and retry with rationaleAcknowledged=true only after the user proceeds.
  Future<NoryxActionPermissionResult> requestPermissionFor(
    String feature, {
    bool rationaleAcknowledged = false,
  }) async {
    if (feature != 'contacts' && feature != 'torch') {
      throw ArgumentError.value(feature, 'feature', 'Unsupported permission feature');
    }
    final map = await _channel.invokeMapMethod<Object?, Object?>(
      'requestActionPermission',
      {
        'feature': feature,
        'rationaleAcknowledged': rationaleAcknowledged,
      },
    );
    if (map == null) {
      throw PlatformException(
        code: 'EMPTY_PERMISSION_RESULT',
        message: 'Native permission handler returned no result',
      );
    }
    return NoryxActionPermissionResult(
      status: map['status'] as String? ?? 'unknown',
      feature: map['feature'] as String? ?? feature,
    );
  }

  /// Opens Android app details only after the UI explains that the user must
  /// change a previously denied permission in system settings.
  Future<void> openPermissionSettings() =>
      _channel.invokeMethod<void>('openPermissionSettings');

  Future<List<Map<Object?, Object?>>> searchContacts(String name) async {
    final result = await _channel.invokeMapMethod<Object?, Object?>(
      'searchContacts',
      {'name': name},
    );
    final rows = result?['items'] as List<Object?>? ?? const [];
    return rows
        .map((row) => row! as Map<Object?, Object?>)
        .toList(growable: false);
  }

  String _encodePayload(Map<String, Object?> payload) {
    final keys = payload.keys.toList()..sort();
    final ordered = <String, Object?>{for (final key in keys) key: payload[key]};
    return jsonEncode(ordered);
  }
}

/// Always previews the exact action in the visible app before calling native
/// execution. Device authentication is invoked natively when required.
Future<Map<Object?, Object?>?> confirmNoryxAction(
  BuildContext context,
  NoryxPreparedAction action,
) async {
  if (action.decision == 'DENIED_NOT_ALLOWLISTED' ||
      action.decision.startsWith('DENIED_')) {
    throw PlatformException(
      code: action.decision,
      message: action.explanation,
    );
  }

  final approved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Confirm action'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(action.preview),
          const SizedBox(height: 12),
          Text('Risk: ${action.risk}'),
          if (action.requiresDeviceAuthentication)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Device biometric confirmation will be required.'),
            ),
          const SizedBox(height: 12),
          Text(
            'SHA-256: ${action.payloadSha256}',
            style: Theme.of(dialogContext).textTheme.labelSmall,
          ),
          const SizedBox(height: 8),
          Text(
            action.explanation,
            style: Theme.of(dialogContext).textTheme.bodySmall,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Confirm'),
        ),
      ],
    ),
  );

  if (approved != true) {
    await NoryxActionBridge.instance.cancel(action);
    return null;
  }
  return NoryxActionBridge.instance.confirm(action, confirmed: true);
}
