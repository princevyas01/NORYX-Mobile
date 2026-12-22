import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract interface class GeminiCredentialStore {
  Future<void> saveGeminiKey(String value);
  Future<String?> readGeminiKey();
  Future<void> deleteGeminiKey();
  Future<void> saveGeminiModel(String value);
  Future<String> readGeminiModel();
  Future<void> deleteGeminiModel();
  Future<bool> isGeminiEnabled();
  Future<void> setGeminiEnabled(bool enabled);
}

class SecureStore implements GeminiCredentialStore {
  SecureStore._();

  static final instance = SecureStore._();
  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  static const _geminiKey = 'gemini_api_key';
  static const _geminiModel = 'gemini_model';
  static const _geminiEnabled = 'gemini_enabled';

  @override
  Future<void> saveGeminiKey(String value) =>
      _storage.write(key: _geminiKey, value: value.trim());

  @override
  Future<String?> readGeminiKey() => _storage.read(key: _geminiKey);

  @override
  Future<void> deleteGeminiKey() => _storage.delete(key: _geminiKey);

  @override
  Future<void> saveGeminiModel(String value) =>
      _storage.write(key: _geminiModel, value: value);

  @override
  Future<String> readGeminiModel() async {
    try {
      return await _storage.read(key: _geminiModel) ?? '';
    } on PlatformException {
      return '';
    }
  }

  @override
  Future<void> deleteGeminiModel() => _storage.delete(key: _geminiModel);

  @override
  Future<bool> isGeminiEnabled() async {
    try {
      return (await _storage.read(key: _geminiEnabled)) == 'true';
    } on PlatformException {
      // Fail closed on corrupt/unreadable storage.
      return false;
    }
  }

  @override
  Future<void> setGeminiEnabled(bool enabled) => _storage.write(
        key: _geminiEnabled,
        value: enabled ? 'true' : 'false',
      );
}
