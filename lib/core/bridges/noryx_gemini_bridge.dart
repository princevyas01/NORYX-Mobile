import 'package:flutter/services.dart';

class NoryxCloudConsentPrompt {
  const NoryxCloudConsentPrompt({
    required this.requestId,
    required this.taskType,
    required this.modelId,
    required this.reason,
    required this.contentDisclosure,
    required this.dataCategories,
    required this.includesPersonalData,
    required this.payloadSha256Prefix,
    required this.payloadSha256,
    required this.payloadSizeBytes,
  });

  final String requestId;
  final String taskType;
  final String modelId;
  final String reason;
  final String contentDisclosure;
  final List<String> dataCategories;
  final bool includesPersonalData;
  final String payloadSha256Prefix;
  final String payloadSha256;
  final int payloadSizeBytes;

  factory NoryxCloudConsentPrompt.fromMap(Map<String, dynamic> map) {
    return NoryxCloudConsentPrompt(
      requestId: map['requestId'] as String,
      taskType: map['taskType'] as String,
      modelId: map['modelId'] as String,
      reason: map['reason'] as String,
      contentDisclosure: map['contentDisclosure'] as String,
      dataCategories: (map['dataCategories'] as List<dynamic>).cast<String>(),
      includesPersonalData: map['includesPersonalData'] as bool,
      payloadSha256Prefix: map['payloadSha256Prefix'] as String,
      payloadSha256: map['payloadSha256'] as String,
      payloadSizeBytes: map['payloadSizeBytes'] as int,
    );
  }
}

class NoryxGeminiBridge {
  static const MethodChannel _channel = MethodChannel('com.noryx.mobile/gemini');

  Future<Map<String, dynamic>> settings() async {
    return (await _channel.invokeMapMethod<String, dynamic>('settings')) ??
        const <String, dynamic>{};
  }

  Future<void> setCloudEnabled(bool enabled) =>
      _channel.invokeMethod<void>('setCloudEnabled', {'enabled': enabled});

  Future<void> saveApiKey(String apiKey) =>
      _channel.invokeMethod<void>('saveApiKey', {'apiKey': apiKey});

  Future<void> deleteApiKey() =>
      _channel.invokeMethod<void>('deleteApiKey');

  Future<NoryxCloudConsentPrompt?> prepare({
    required String taskType,
    required String modelId,
    required String reasonLocalIsInsufficient,
    required String contentDisclosure,
    required List<String> dataCategories,
    required bool includesPersonalData,
    required String exactPayloadJson,
    required bool explicitlyRequestedGemini,
    required bool localCapabilityInsufficient,
  }) async {
    final response = await _channel.invokeMapMethod<String, dynamic>(
      'prepareCloudRequest',
      {
        'taskType': taskType,
        'modelId': modelId,
        'reasonLocalIsInsufficient': reasonLocalIsInsufficient,
        'contentDisclosure': contentDisclosure,
        'dataCategories': dataCategories,
        'includesPersonalData': includesPersonalData,
        'payloadJson': exactPayloadJson,
        'userInitiated': true,
        'explicitlyRequestedGemini': explicitlyRequestedGemini,
        'localCapabilityInsufficient': localCapabilityInsufficient,
      },
    );
    if (response == null ||
        response['decision'] != 'PROMPT_REQUIRED') {
      final decision = response?['decision'] ?? 'UNKNOWN';
      final explanation = response?['explanation'] ?? 'Cloud request was not prepared';
      throw StateError('$decision: $explanation');
    }
    return NoryxCloudConsentPrompt.fromMap(response);
  }

  Future<String> approveAndSend({
    required NoryxCloudConsentPrompt prompt,
    required bool confirmed,
  }) async {
    final response = await _channel.invokeMapMethod<String, dynamic>(
      'approveAndSend',
      {
        'requestId': prompt.requestId,
        'displayedPayloadSha256': prompt.payloadSha256,
        'confirmed': confirmed,
      },
    );
    if (response == null || response['decision'] != 'SENT') {
      throw StateError(
        '${response?['decision'] ?? 'UNKNOWN'}: '
        '${response?['explanation'] ?? 'Gemini request failed'}',
      );
    }
    return response['text'] as String? ?? '';
  }

}
