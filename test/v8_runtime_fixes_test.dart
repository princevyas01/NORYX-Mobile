import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/models/noryx_state.dart';
import 'package:noryx_mobile/core/services/action_router.dart';
import 'package:noryx_mobile/core/services/local_runtime_preferences.dart';

class _FakeStorage implements KeyValueStorage {
  final Map<String, String> values = {};
  final Set<String> corruptKeys = {};
  final List<String> deletedKeys = [];
  int reads = 0;

  @override
  Future<String?> read(String key) async {
    reads++;
    if (corruptKeys.contains(key)) {
      throw PlatformException(
        code: 'Exception encountered',
        message: 'java.lang.IllegalArgumentException: bad base-64',
      );
    }
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    corruptKeys.remove(key);
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    deletedKeys.add(key);
    corruptKeys.remove(key);
    values.remove(key);
  }
}

void main() {
  test('recovers cleanly when FlutterSecureStorage throws bad base-64', () async {
    final fake = _FakeStorage()
      ..corruptKeys.addAll([
        'local_runtime_context_size',
        'local_runtime_selected_model_path',
        'local_runtime_selected_role_asr',
      ])
      ..values['local_runtime_selected_role_tts'] = 'tts-piper-en-amy-int8';

    final prefs = LocalRuntimePreferences.forTesting(fake);

    final config = await prefs.read();
    expect(config.contextSize, 2048);
    expect(config.maxTokens, 128);
    expect(prefs.lastStorageWarning, contains('bad base-64'));
    expect(fake.deletedKeys, contains('local_runtime_context_size'));

    expect(await prefs.readSelectedModelPath(), isNull);
    expect(await prefs.readSelectedRoleModel(ModelRole.asr), isNull);
    // Healthy unrelated key is preserved untouched!
    expect(await prefs.readSelectedRoleModel(ModelRole.tts), 'tts-piper-en-amy-int8');

    // Caching prevents repeated platform reads.
    final readsAfterFirst = fake.reads;
    await prefs.read();
    await prefs.readSelectedRoleModel(ModelRole.tts);
    expect(fake.reads, readsAfterFirst);
  });

  test('normalizeSpokenCommand strips Whisper verb commas and Hinglish torch verbs', () {
    expect(ActionRouter.normalizeSpokenCommand('Play, Kesariya.'), 'Play Kesariya');
    expect(ActionRouter.normalizeSpokenCommand('Call, Mummy.'), 'Call Mummy');
    expect(ActionRouter.normalizeSpokenCommand('Open, WhatsApp!'), 'Open WhatsApp');
    expect(ActionRouter.normalizeSpokenCommand('torch jalao'), 'turn on flashlight');
    expect(ActionRouter.normalizeSpokenCommand('flashlight band karo'), 'turn off flashlight');
  });
}
