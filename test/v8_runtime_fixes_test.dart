import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/models/noryx_state.dart';
import 'package:noryx_mobile/core/models/recommended_model_catalog.dart';
import 'package:noryx_mobile/core/services/action_router.dart';
import 'package:noryx_mobile/core/services/action_security_service.dart';
import 'package:noryx_mobile/core/services/gemini_service.dart';
import 'package:noryx_mobile/core/services/local_runtime_preferences.dart';
import 'package:noryx_mobile/core/services/noryx_tts_service.dart';
import 'package:noryx_mobile/core/services/noryx_voice_assistant_service.dart';
import 'package:noryx_mobile/core/services/owner_voice_service.dart';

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

  test('instant offline intents answer clock and greetings without LLM', () async {
    final router = ActionRouter();
    final hi = await router.execute('hello', principal: ActionPrincipal.interactiveUi);
    expect(hi.handled, isTrue);
    final time = await router.execute('what time is it', principal: ActionPrincipal.interactiveUi);
    expect(time.handled, isTrue);
    expect(time.message, contains(':'));
    final date = await router.execute('what day is today', principal: ActionPrincipal.interactiveUi);
    expect(date.handled, isTrue);
    expect(date.message, startsWith('Today is '));
  });

  test('flexible vocabulary matcher handles scrambled English/Hinglish/Marathi scripts without LLM', () async {
    final router = ActionRouter();
    expect(ActionRouter.normalizeSpokenCommand('mummy la zara call kar'), 'call mummy');
    expect(ActionRouter.normalizeSpokenCommand('hey yaar instagram zara khol do na'), 'open instagram');
    expect(ActionRouter.normalizeSpokenCommand('gaana baja kesariya'), 'play kesariya');
    expect(ActionRouter.normalizeSpokenCommand('light jalao'), 'turn on flashlight');
    expect(ActionRouter.normalizeSpokenCommand('note likh lo buy milk'), 'create a note buy milk');
    final time = await router.execute('abhi kitne baje hai time', principal: ActionPrincipal.interactiveUi);
    expect(time.handled, isTrue);
    expect(time.message, contains(':'));
    final day = await router.execute('aaj kaun sa din hai', principal: ActionPrincipal.interactiveUi);
    expect(day.handled, isTrue);
    expect(day.message, startsWith('Today is '));
  });

  test('fast ASR catalog includes verified Moonshine Tiny and SenseVoice INT8 packs', () {
    final asr = catalogEntriesForRole(ModelRole.asr);
    final moonshine = asr.firstWhere((e) => e.id == 'asr-moonshine-tiny-en-int8');
    final senseVoice = asr.firstWhere((e) => e.id == 'asr-sense-voice-int8');
    expect(moonshine.expectedSha256?.length, 64);
    expect(moonshine.extractFileNames, containsAll(['encoder_model.ort', 'decoder_model_merged.ort', 'tokens.txt']));
    expect(senseVoice.expectedSha256?.length, 64);
    expect(senseVoice.extractFileNames, containsAll(['model.int8.onnx', 'tokens.txt']));
  });

  test('GeminiService privacy shutdown blocks API key read while listening or calling', () async {
    final prev = GeminiService.externalPrivacyLock;
    try {
      GeminiService.externalPrivacyLock = () => true;
      expect(GeminiService.isPrivacyShutdownActive, isTrue);
      final service = GeminiService();
      await expectLater(
        () => service.generate(
          consent: CloudConsentGrant(
            taskId: 'privacy_lock_test_1',
            exactText: 'hello',
            reason: 'manual test',
            approvedAt: DateTime.now(),
          ),
        ),
        throwsA(isA<StateError>()),
      );
      service.close();

      GeminiService.externalPrivacyLock = () => false;
      await GeminiService.runWithPrivacyLock(() async {
        expect(GeminiService.isPrivacyShutdownActive, isTrue);
      });
      expect(GeminiService.isPrivacyShutdownActive, isFalse);
    } finally {
      GeminiService.externalPrivacyLock = prev;
    }
  });

  test('hands-free Quick Contacts calling defaults on, persists toggles, and recovers corrupt storage', () async {
    final fake = _FakeStorage();
    final prefs = LocalRuntimePreferences.forTesting(fake);

    expect(await prefs.readHandsFreeQuickCall(), isTrue);

    await prefs.saveHandsFreeQuickCall(false);
    expect(await prefs.readHandsFreeQuickCall(forceRefresh: true), isFalse);

    await prefs.saveHandsFreeQuickCall(true);
    expect(await prefs.readHandsFreeQuickCall(forceRefresh: true), isTrue);

    fake.corruptKeys.add('local_runtime_hands_free_quick_call');
    prefs.clearMemoryCache();
    expect(await prefs.readHandsFreeQuickCall(), isTrue);
    expect(fake.deletedKeys, contains('local_runtime_hands_free_quick_call'));
  });

  test('fast offline device TTS defaults off (Kokoro natural primary), persists toggles, caches, and recovers corrupt storage', () async {
    final fake = _FakeStorage();
    final prefs = LocalRuntimePreferences.forTesting(fake);

    expect(await prefs.readFastDeviceTts(), isFalse);
    final readsAfterDefault = fake.reads;
    expect(await prefs.readFastDeviceTts(), isFalse);
    expect(fake.reads, readsAfterDefault);

    await prefs.saveFastDeviceTts(true);
    expect(await prefs.readFastDeviceTts(forceRefresh: true), isTrue);

    await prefs.saveFastDeviceTts(false);
    expect(await prefs.readFastDeviceTts(forceRefresh: true), isFalse);

    fake.corruptKeys.add('local_runtime_fast_device_tts_v2');
    prefs.clearMemoryCache();
    expect(await prefs.readFastDeviceTts(), isFalse);
    expect(fake.deletedKeys, contains('local_runtime_fast_device_tts_v2'));
  });

  test('TTS sanitizer, tighter natural chunking, and Kokoro-default remain intact', () {
    expect(NoryxTtsService.instance.fastDeviceTts.value, isFalse);
    expect(
      NoryxTtsService.prepareForSpeech('**Status:** 75% (0.46s < 0.55s) — https://example.com'),
      'Status: 75 percent , link',
    );
    final chunks = NoryxTtsService.splitIntoSpeechChunks(
      'Battery is healthy at seventy five percent right now, '
      'storage has plenty of free space available on device, '
      'and all offline voice packs are verified.',
    );
    expect(chunks.length, greaterThanOrEqualTo(2));
    for (final chunk in chunks) {
      expect(chunk.length, lessThanOrEqualTo(90));
    }
  });

  test('voice endpointing, owner threshold, anti-loop guard, and RMS trim pad avoid clipping', () {
    expect(OwnerVoiceService.minVerifyVoicedSeconds, closeTo(0.35, 1e-6));
    expect(NoryxVoiceAssistantService.debugSpeechRmsThreshold, closeTo(0.007, 1e-6));
    expect(NoryxVoiceAssistantService.debugEndpointMinSpeechMs, equals(500));
    expect(NoryxVoiceAssistantService.debugEndpointSilenceMs, equals(900));
    expect(NoryxVoiceAssistantService.debugCallConfirmSilenceMs, equals(650));
    expect(NoryxVoiceAssistantService.debugMaxCmdSamples, equals(16000 * 8));
    expect(NoryxVoiceAssistantService.debugPostTtsSuppressMs, equals(1400));
    expect(NoryxVoiceAssistantService.debugQuietTurnCooldownMs, equals(2500));

    // Silent/too-short wake turn (score <= 0, not explicit PTT) must NEVER speak aloud.
    expect(
      NoryxVoiceAssistantService.shouldSpeakOwnerFailure(
        speakReply: true,
        isExplicitPtt: false,
        score: 0.0,
      ),
      isFalse,
    );
    // Real mismatched speaker (score > 0) or explicit PTT still speaks aloud.
    expect(
      NoryxVoiceAssistantService.shouldSpeakOwnerFailure(
        speakReply: true,
        isExplicitPtt: false,
        score: 0.21,
      ),
      isTrue,
    );
    expect(
      NoryxVoiceAssistantService.shouldSpeakOwnerFailure(
        speakReply: true,
        isExplicitPtt: true,
        score: 0.0,
      ),
      isTrue,
    );

    // Synthesize 200ms soft speech flanked by 300ms silence; trim must retain 250ms head/tail pad.
    final raw = Float32List(12800);
    for (var i = 4800; i < 8000; i++) {
      raw[i] = 0.015;
    }
    final trimmed = NoryxVoiceAssistantService.trimCommandAudioForTest(raw);
    expect(trimmed.length, greaterThanOrEqualTo(3200 + 4000 * 2));
  });

  test('normalizes Hey Jarvis and Jarvis one-breath commands cleanly', () {
    expect(ActionRouter.normalizeSpokenCommand('Hey Jarvis, open WhatsApp.'), equals('open WhatsApp'));
    expect(ActionRouter.normalizeSpokenCommand('Jarvis, check battery.'), equals('check battery'));
    expect(ActionRouter.normalizeSpokenCommand('Okay Jarvis play music'), equals('play music'));
    expect(ActionRouter.normalizeSpokenCommand('Hey Noryx, open YouTube.'), equals('open YouTube'));
  });

  test('detects verbal self-shutdown phrases without matching normal commands', () {
    expect(NoryxVoiceAssistantService.isSelfShutdownCommand('close yourself'), isTrue);
    expect(NoryxVoiceAssistantService.isSelfShutdownCommand('close jarvis'), isTrue);
    expect(NoryxVoiceAssistantService.isSelfShutdownCommand('stop listening'), isTrue);
    expect(NoryxVoiceAssistantService.isSelfShutdownCommand('close the application'), isTrue);
    expect(NoryxVoiceAssistantService.isSelfShutdownCommand('turn off microphone'), isTrue);
    expect(NoryxVoiceAssistantService.isSelfShutdownCommand('open WhatsApp'), isFalse);
    expect(NoryxVoiceAssistantService.isSelfShutdownCommand('check battery'), isFalse);
    expect(NoryxVoiceAssistantService.isSelfShutdownCommand('close WhatsApp'), isFalse);
  });

  test('builds crisp even PCM16 chimes and defaults chimeOnlyReplies to true', () async {
    for (final kind in NoryxChimeKind.values) {
      final bytes = NoryxTtsService.buildChimePcm16(kind);
      expect(bytes.length, greaterThan(2000));
      expect(bytes.length.isEven, isTrue);
      expect(bytes.length, lessThan(16000 * 2)); // < 1 s
    }
    final store = _FakeStorage();
    final prefs = LocalRuntimePreferences.forTesting(store);
    expect(await prefs.readChimeOnlyReplies(forceRefresh: true), isTrue);
    await prefs.saveChimeOnlyReplies(false);
    expect(await prefs.readChimeOnlyReplies(forceRefresh: true), isFalse);
  });

  test('Whisper Stage-2 Jarvis wake verifier matches accent variants and extracts command', () {
    expect(NoryxVoiceAssistantService.hasJarvisWakePhrase('Hey Jarvis, open WhatsApp.'), isTrue);
    expect(NoryxVoiceAssistantService.hasJarvisWakePhrase('Hey Jervis check battery'), isTrue);
    expect(NoryxVoiceAssistantService.hasJarvisWakePhrase('Jarvis.'), isTrue);
    expect(NoryxVoiceAssistantService.hasJarvisWakePhrase('Okay jarvis close yourself'), isTrue);
    expect(NoryxVoiceAssistantService.hasJarvisWakePhrase('Are you a fool'), isFalse);
    expect(NoryxVoiceAssistantService.hasJarvisWakePhrase('Open WhatsApp right now'), isFalse);
    expect(NoryxVoiceAssistantService.hasJarvisWakePhrase('I love JavaScript'), isFalse);
    expect(
      NoryxVoiceAssistantService.stripWakePrefixForCommand('Hey Jarvis, open WhatsApp.'),
      equals('open WhatsApp'),
    );
    expect(NoryxVoiceAssistantService.stripWakePrefixForCommand('Hey Jarvis.'), equals(''));
    expect(
      NoryxVoiceAssistantService.stripWakePrefixForCommand('Jarvis, close yourself.'),
      equals('close yourself'),
    );
  });

  test('compactVoicedFrames strips silent mid-utterance gaps for cleaner speaker embeddings', () {
    expect(OwnerVoiceService.defaultThreshold, closeTo(0.30, 1e-6));
    // 10 frames speech, 20 frames silence, 10 frames speech (320 samples/frame)
    final buf = Float32List(40 * 320);
    for (var i = 0; i < 10 * 320; i++) {
      buf[i] = 0.08;
    }
    for (var i = 30 * 320; i < 40 * 320; i++) {
      buf[i] = 0.08;
    }
    final compact = OwnerVoiceService.compactVoicedFrames(buf);
    expect(compact.length, equals(20 * 320));
    expect(OwnerVoiceService.compactVoicedFrames(Float32List(3200)), isEmpty);
  });
}
