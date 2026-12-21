import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:noryx_mobile/core/models/noryx_state.dart';
import 'package:noryx_mobile/core/services/gemini_service.dart';
import 'package:noryx_mobile/core/services/model_store.dart';
import 'package:noryx_mobile/core/services/runtime_journal.dart';
import 'package:noryx_mobile/core/storage/secure_store.dart';

void main() {
  group('NORYX domain values', () {
    test('model role labels are stable and user-facing', () {
      expect(ModelRole.kws.label, 'Wake word');
      expect(ModelRole.speaker.label, 'Owner verification');
      expect(ModelRole.llm.label, 'Local language model');
    });

    test('device snapshot safely parses Android bridge values', () {
      final snapshot = DeviceSnapshot.fromMap({
        'model': 'RMX0000',
        'manufacturer': 'realme',
        'androidVersion': '16',
        'socModel': 'Snapdragon Test',
        'cpuCores': 8,
        'apiLevel': 36,
        'supportedAbis': ['arm64-v8a'],
        'totalRamBytes': 8 * 1024 * 1024 * 1024,
        'availableRamBytes': 3 * 1024 * 1024 * 1024,
        'freeStorageBytes': 10 * 1024 * 1024 * 1024,
        'batteryPercent': 72,
        'thermalStatus': 'none',
        'lowMemory': true,
        'memoryThresholdBytes': 512 * 1024 * 1024,
        'is64BitProcess': true,
      });
      expect(snapshot.manufacturer, 'realme');
      expect(snapshot.apiLevel, 36);
      expect(snapshot.socModel, 'Snapdragon Test');
      expect(snapshot.cpuCores, 8);
      expect(snapshot.supportedAbis.single, 'arm64-v8a');
      expect(snapshot.batteryPercent, 72);
      expect(snapshot.lowMemory, isTrue);
      expect(snapshot.memoryThresholdBytes, 512 * 1024 * 1024);
      expect(snapshot.is64BitProcess, isTrue);
    });

    test('device snapshot tolerates missing optional native fields', () {
      final snapshot = DeviceSnapshot.fromMap(const {});
      expect(snapshot.model, 'Unknown');
      expect(snapshot.apiLevel, 0);
      expect(snapshot.socModel, 'Unknown');
      expect(snapshot.cpuCores, 0);
      expect(snapshot.supportedAbis, isEmpty);
      expect(snapshot.batteryPercent, -1);
      expect(snapshot.is64BitProcess, isFalse);
    });

    test('contact match parsing has safe empty defaults', () {
      final contact = ContactMatch.fromMap(const {'id': '42', 'name': 'Rahul', 'number': '+911234567890'});
      expect(contact.id, '42');
      expect(contact.name, 'Rahul');
      expect(contact.number, '+911234567890');
    });

    test('model import names are reduced to safe leaf filenames', () {
      expect(ModelStore.safeModelFileName(r'C:\models\wake model.onnx'), 'wake_model.onnx');
      expect(ModelStore.safeModelFileName('../encoder.int8.onnx'), 'encoder.int8.onnx');
    });

    test('model import rejects reserved metadata and interrupted-copy names', () {
      for (final name in [
        'manifest.json',
        'manifest.json.bak',
        'manifest.json.corrupt_123.bak',
        'weights.onnx.part',
        'weights.onnx.tmp',
        'weights.onnx.bak',
        '..',
        '.',
        '',
      ]) {
        expect(() => ModelStore.safeModelFileName(name), throwsArgumentError, reason: name);
      }
    });
  });

  group('Gemini network policy', () {
    test('disabled integration blocks validation and generation before HTTP', () async {
      final credentials = _FakeGeminiCredentials(enabled: false);
      var requests = 0;
      final service = GeminiService(
        secureStore: credentials,
        replayRegistry: GeminiConsentReplayRegistry(),
        client: MockClient((_) async {
          requests++;
          return http.Response('{}', 200);
        }),
      );
      addTearDown(service.close);

      await expectLater(
        service.validateKeyAndListModels(
          consent: GeminiValidationConsent(
            requestId: 'disabled-validation',
            approvedAt: DateTime.now(),
          ),
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        service.generate(
          consent: CloudConsentGrant(
            taskId: 'disabled-task',
            exactText: 'private task text',
            reason: 'test',
            approvedAt: DateTime.now(),
          ),
        ),
        throwsA(isA<StateError>()),
      );
      expect(requests, 0);
    });

    test('API-key validation is an explicit metadata-only Models API request', () async {
      final credentials = _FakeGeminiCredentials(enabled: true);
      http.Request? captured;
      final service = GeminiService(
        secureStore: credentials,
        replayRegistry: GeminiConsentReplayRegistry(),
        client: MockClient((request) async {
          captured = request;
          return http.Response(
            '{"models":[{"name":"models/gemini-test","supportedGenerationMethods":["generateContent"]},{"name":"models/embed-test","supportedGenerationMethods":["embedContent"]}]}',
            200,
          );
        }),
      );
      addTearDown(service.close);

      expect(
        await service.validateKeyAndListModels(
          consent: GeminiValidationConsent(
            requestId: 'models-validation-success',
            approvedAt: DateTime.now(),
          ),
        ),
        ['gemini-test'],
      );
      expect(captured?.method, 'GET');
      expect(captured?.url.path, '/v1beta/models');
      expect(captured?.headers['x-goog-api-key'], credentials.apiKey);
      expect(captured?.body, isEmpty);
    });

    test('generation sends exact consented text and rejects concurrent grant replay', () async {
      final credentials = _FakeGeminiCredentials(enabled: true);
      final requests = <http.Request>[];
      final service = GeminiService(
        secureStore: credentials,
        replayRegistry: GeminiConsentReplayRegistry(),
        client: MockClient((request) async {
          requests.add(request);
          return http.Response(
            '{"candidates":[{"content":{"parts":[{"text":"response"}]}}]}',
            200,
          );
        }),
      );
      addTearDown(service.close);
      final grant = CloudConsentGrant(
        taskId: 'single-use-task',
        exactText: 'Only this approved text',
        reason: 'Explicit user choice',
        approvedAt: DateTime.now(),
      );

      final firstRequest = service.generate(consent: grant);
      await expectLater(
        service.generate(consent: grant),
        throwsA(isA<StateError>()),
      );
      expect(await firstRequest, 'response');
      expect(requests, hasLength(1));
      expect(requests.single.headers['x-goog-api-key'], credentials.apiKey);
      expect(requests.single.url.path, contains(':generateContent'));
      expect(requests.single.body, contains('Only this approved text'));
      expect(requests.single.body, isNot(contains('not approved')));
    });

    test('a disable observed immediately before dispatch prevents HTTP', () async {
      final credentials = _FakeGeminiCredentials(enabled: true, enabledReads: [true, false]);
      var requests = 0;
      final service = GeminiService(
        secureStore: credentials,
        replayRegistry: GeminiConsentReplayRegistry(),
        client: MockClient((_) async {
          requests++;
          return http.Response('{"candidates":[]}', 200);
        }),
      );
      addTearDown(service.close);

      await expectLater(
        service.generate(
          consent: CloudConsentGrant(
            taskId: 'disable-race',
            exactText: 'private text',
            reason: 'test',
            approvedAt: DateTime.now(),
          ),
        ),
        throwsA(isA<StateError>()),
      );
      expect(requests, 0);
    });

    test('stored model identifiers cannot inject a URL path', () async {
      final credentials = _FakeGeminiCredentials(enabled: true)..model = '../other-endpoint';
      var requests = 0;
      final service = GeminiService(
        secureStore: credentials,
        replayRegistry: GeminiConsentReplayRegistry(),
        client: MockClient((_) async {
          requests++;
          return http.Response('{}', 200);
        }),
      );
      addTearDown(service.close);

      await expectLater(
        service.generate(
          consent: CloudConsentGrant(
            taskId: 'invalid-model-id',
            exactText: 'private text',
            reason: 'test',
            approvedAt: DateTime.now(),
          ),
        ),
        throwsA(isA<StateError>()),
      );
      expect(requests, 0);
    });

    test('expired consent is rejected without an HTTP request', () async {
      final credentials = _FakeGeminiCredentials(enabled: true);
      var requests = 0;
      final service = GeminiService(
        secureStore: credentials,
        replayRegistry: GeminiConsentReplayRegistry(),
        client: MockClient((_) async {
          requests++;
          return http.Response('{}', 200);
        }),
      );
      addTearDown(service.close);

      await expectLater(
        service.generate(
          consent: CloudConsentGrant(
            taskId: 'expired-task',
            exactText: 'private text',
            reason: 'test',
            approvedAt: DateTime.now().subtract(const Duration(minutes: 3)),
          ),
        ),
        throwsA(isA<StateError>()),
      );
      expect(requests, 0);
    });


    test(
      'consent identifiers, reasons and UTF-8 payloads are bounded before HTTP',
      () async {
        final credentials = _FakeGeminiCredentials(enabled: true);
        var requests = 0;
        final service = GeminiService(
          secureStore: credentials,
          replayRegistry: GeminiConsentReplayRegistry(),
          client: MockClient((_) async {
            requests++;
            return http.Response(
              '{"candidates":[{"content":{"parts":[{"text":"ok"}]}}]}',
              200,
            );
          }),
        );
        addTearDown(service.close);
        final now = DateTime.now();

        Future<void> rejected({
          required String taskId,
          required String exactText,
          required String reason,
        }) async {
          await expectLater(
            service.generate(
              consent: CloudConsentGrant(
                taskId: taskId,
                exactText: exactText,
                reason: reason,
                approvedAt: now,
              ),
            ),
            throwsA(isA<ArgumentError>()),
          );
        }

        await rejected(
          taskId: List<String>.filled(129, 'x').join(),
          exactText: 'private text',
          reason: 'approved by user',
        );
        await rejected(
          taskId: 'oversized-payload',
          exactText: List<String>.filled(32769, 'é').join(),
          reason: 'approved by user',
        );
        await rejected(
          taskId: 'oversized-reason',
          exactText: 'private text',
          reason: List<String>.filled(241, 'r').join(),
        );
        expect(requests, 0);
      },
    );

    test(
      'cloud consent diagnostics never persist task IDs, reasons or prompt text',
      () async {
        final directory =
            await Directory.systemTemp.createTemp('noryx-gemini-journal-');
        addTearDown(() async {
          if (await directory.exists()) {
            await directory.delete(recursive: true);
          }
        });
        final journal = RuntimeJournal.forTesting(directory);
        await journal.initialize();
        final credentials = _FakeGeminiCredentials(enabled: true);
        final service = GeminiService(
          secureStore: credentials,
          journal: journal,
          replayRegistry: GeminiConsentReplayRegistry(),
          client: MockClient(
            (_) async => http.Response(
              '{"candidates":[{"content":{"parts":[{"text":"ok"}]}}]}',
              200,
            ),
          ),
        );
        addTearDown(service.close);

        const privateTaskId = 'private_task_identifier_9182';
        const privateReason = 'Personal context: contact number 5550100199';
        const privatePrompt = 'Summarize my private appointment with Alex';
        await service.generate(
          consent: CloudConsentGrant(
            taskId: privateTaskId,
            exactText: privatePrompt,
            reason: privateReason,
            approvedAt: DateTime.now(),
          ),
        );

        final records = await journal.readRecent(maxLines: 20);
        expect(records, contains('gemini_request_approved'));
        expect(records, isNot(contains(privateTaskId)));
        expect(records, isNot(contains(privateReason)));
        expect(records, isNot(contains(privatePrompt)));
        expect(records, contains('textBytes'));
      },
    );

    test(
      'consent limits accept values exactly at their documented maxima',
      () async {
        final credentials = _FakeGeminiCredentials(enabled: true);
        var requests = 0;
        final service = GeminiService(
          secureStore: credentials,
          replayRegistry: GeminiConsentReplayRegistry(),
          client: MockClient((_) async {
            requests++;
            return http.Response(
              '{"candidates":[{"content":{"parts":[{"text":"ok"}]}}]}',
              200,
            );
          }),
        );
        addTearDown(service.close);

        final result = await service.generate(
          consent: CloudConsentGrant(
            taskId: List<String>.filled(128, 'a').join(),
            exactText: List<String>.filled(
              GeminiService.maximumConsentPayloadBytes,
              'a',
            ).join(),
            reason: List<String>.filled(
              GeminiService.maximumConsentReasonCharacters,
              'r',
            ).join(),
            approvedAt: DateTime.now(),
          ),
        );

        expect(result, 'ok');
        expect(requests, 1);
      },
    );

    test(
      'replay registry fails closed at capacity without evicting live IDs',
      () async {
        final credentials = _FakeGeminiCredentials(enabled: true);
        var now = DateTime.now();
        var requests = 0;
        final service = GeminiService(
          secureStore: credentials,
          clock: () => now,
          replayRegistry: GeminiConsentReplayRegistry(),
          client: MockClient((_) async {
            requests++;
            return http.Response(
              '{"candidates":[{"content":{"parts":[{"text":"ok"}]}}]}',
              200,
            );
          }),
        );
        addTearDown(service.close);

        CloudConsentGrant grant(String taskId, DateTime approvedAt) =>
            CloudConsentGrant(
              taskId: taskId,
              exactText: 'approved payload',
              reason: 'explicit user approval',
              approvedAt: approvedAt,
            );

        for (var index = 0;
            index < GeminiService.maximumRememberedConsentIds;
            index++) {
          await service.generate(consent: grant('capacity-$index', now));
        }
        expect(requests, GeminiService.maximumRememberedConsentIds);

        await expectLater(
          service.generate(consent: grant('capacity-overflow', now)),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          service.generate(consent: grant('capacity-0', now)),
          throwsA(isA<StateError>()),
        );
        expect(requests, GeminiService.maximumRememberedConsentIds);

        now = now.add(const Duration(minutes: 3));
        await service.generate(consent: grant('capacity-overflow', now));
        expect(requests, GeminiService.maximumRememberedConsentIds + 1);
      },
    );

    test(
      'separate Gemini services share one-use consent replay protection',
      () async {
        final credentials = _FakeGeminiCredentials(enabled: true);
        var requests = 0;
        MockClient client() => MockClient((_) async {
              requests++;
              return http.Response(
                '{"candidates":[{"content":{"parts":[{"text":"ok"}]}}]}',
                200,
              );
            });
        final firstService = GeminiService(
          secureStore: credentials,
          client: client(),
        );
        final secondService = GeminiService(
          secureStore: credentials,
          client: client(),
        );
        addTearDown(firstService.close);
        addTearDown(secondService.close);
        final grant = CloudConsentGrant(
          taskId: 'shared-registry-${DateTime.now().microsecondsSinceEpoch}',
          exactText: 'one approved task',
          reason: 'explicit user approval',
          approvedAt: DateTime.now(),
        );

        await firstService.generate(consent: grant);
        await expectLater(
          secondService.generate(consent: grant),
          throwsA(isA<StateError>()),
        );
        expect(requests, 1);
      },
    );

    test(
      'metadata validation requires fresh, single-use approval across services',
      () async {
        final credentials = _FakeGeminiCredentials(enabled: true);
        var requests = 0;
        MockClient client() => MockClient((request) async {
              requests++;
              expect(request.method, 'GET');
              expect(request.url.path, '/v1beta/models');
              return http.Response(
                '{"models":[{"name":"models/gemini-test","supportedGenerationMethods":["generateContent"]}]}',
                200,
              );
            });
        final first = GeminiService(secureStore: credentials, client: client());
        final second = GeminiService(secureStore: credentials, client: client());
        addTearDown(first.close);
        addTearDown(second.close);
        final consent = GeminiValidationConsent(
          requestId: 'validation-replay-${DateTime.now().microsecondsSinceEpoch}',
          approvedAt: DateTime.now(),
        );

        await first.validateKeyAndListModels(consent: consent);
        await expectLater(
          second.validateKeyAndListModels(consent: consent),
          throwsA(isA<StateError>()),
        );
        expect(requests, 1);
      },
    );

    test('expired or malformed metadata validation consent never reaches HTTP', () async {
      final credentials = _FakeGeminiCredentials(enabled: true);
      var requests = 0;
      final service = GeminiService(
        secureStore: credentials,
        replayRegistry: GeminiConsentReplayRegistry(),
        client: MockClient((_) async {
          requests++;
          return http.Response('{"models":[]}', 200);
        }),
      );
      addTearDown(service.close);

      await expectLater(
        service.validateKeyAndListModels(
          consent: GeminiValidationConsent(
            requestId: 'expired-validation',
            approvedAt: DateTime.now().subtract(const Duration(minutes: 3)),
          ),
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        service.validateKeyAndListModels(
          consent: GeminiValidationConsent(
            requestId: 'invalid/id',
            approvedAt: DateTime.now(),
          ),
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(requests, 0);
    });

    test('API keys are trimmed and header control characters are rejected', () async {
      final credentials = _FakeGeminiCredentials(enabled: true);
      final service = GeminiService(
        secureStore: credentials,
        replayRegistry: GeminiConsentReplayRegistry(),
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(service.close);
      const key = 'AIzaSyDUMMY000000000000000000000000000000';

      await service.saveKey('  $key  ');
      expect(credentials.apiKey, key);
      await expectLater(
        service.saveKey('AIzaSyDUMMY000000000000000000000000000000\r\nInjected: true'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        service.saveKey('AIza SyDUMMY000000000000000000000000000000'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        service.saveKey('AIzaSyDUMMY000000000000000000000000000000é'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        service.saveKey(List<String>.filled(513, 'k').join()),
        throwsA(isA<ArgumentError>()),
      );
      expect(credentials.apiKey, key);
    });

    test('stored model IDs cannot exceed the bounded URL segment length', () async {
      final credentials = _FakeGeminiCredentials(enabled: true);
      final service = GeminiService(
        secureStore: credentials,
        replayRegistry: GeminiConsentReplayRegistry(),
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(service.close);

      await service.setModel(List<String>.filled(128, 'a').join());
      expect(credentials.model.length, 128);
      await expectLater(
        service.setModel(List<String>.filled(129, 'a').join()),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('oversized model-list responses are rejected before JSON parsing', () async {
      final credentials = _FakeGeminiCredentials(enabled: true);
      var requests = 0;
      final service = GeminiService(
        secureStore: credentials,
        replayRegistry: GeminiConsentReplayRegistry(),
        client: MockClient((_) async {
          requests++;
          return http.Response(
            List<String>.filled(GeminiService.maximumModelsResponseBytes + 1, 'x').join(),
            200,
          );
        }),
      );
      addTearDown(service.close);

      await expectLater(
        service.validateKeyAndListModels(
          consent: GeminiValidationConsent(
            requestId: 'oversized-model-response',
            approvedAt: DateTime.now(),
          ),
        ),
        throwsA(isA<StateError>()),
      );
      expect(requests, 1);
    });

    test('chunked model-list responses are bounded even without Content-Length', () async {
      final credentials = _FakeGeminiCredentials(enabled: true);
      final client = _ChunkedGeminiClient((_) async =>
          http.StreamedResponse(
            Stream<List<int>>.fromIterable([
              List<int>.filled(128 * 1024, 65),
              List<int>.filled(128 * 1024 + 1, 66),
            ]),
            200,
          ));
      final service = GeminiService(
        secureStore: credentials,
        replayRegistry: GeminiConsentReplayRegistry(),
        client: client,
      );
      addTearDown(service.close);

      await expectLater(
        service.validateKeyAndListModels(
          consent: GeminiValidationConsent(
            requestId: 'chunked-model-response',
            approvedAt: DateTime.now(),
          ),
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('oversized generation responses are rejected before JSON parsing', () async {
      final credentials = _FakeGeminiCredentials(enabled: true);
      var requests = 0;
      final service = GeminiService(
        secureStore: credentials,
        replayRegistry: GeminiConsentReplayRegistry(),
        client: MockClient((_) async {
          requests++;
          return http.Response(
            List<String>.filled(GeminiService.maximumGenerationResponseBytes + 1, 'x').join(),
            200,
          );
        }),
      );
      addTearDown(service.close);

      await expectLater(
        service.generate(
          consent: CloudConsentGrant(
            taskId: 'oversized-generation-response',
            exactText: 'approved prompt',
            reason: 'approved explicitly',
            approvedAt: DateTime.now(),
          ),
        ),
        throwsA(isA<StateError>()),
      );
      expect(requests, 1);
    });

    test('Gemini validation and generation disable redirects on abortable requests', () async {
      final credentials = _FakeGeminiCredentials(enabled: true);
      final captured = <http.BaseRequest>[];
      final service = GeminiService(
        secureStore: credentials,
        replayRegistry: GeminiConsentReplayRegistry(),
        client: _ChunkedGeminiClient((request) async {
          captured.add(request);
          final body = request.method == 'GET'
              ? '{"models":[{"name":"models/gemini-test","supportedGenerationMethods":["generateContent"]}]}'
              : '{"candidates":[{"content":{"parts":[{"text":"ok"}]}}]}';
          return http.StreamedResponse(
            Stream<List<int>>.value(utf8.encode(body)),
            200,
          );
        }),
      );
      addTearDown(service.close);

      await service.validateKeyAndListModels(
        consent: GeminiValidationConsent(
          requestId: 'redirect-validation',
          approvedAt: DateTime.now(),
        ),
      );
      await service.setModel('gemini-test');
      await service.generate(
        consent: CloudConsentGrant(
          taskId: 'redirect-generation',
          exactText: 'approved prompt',
          reason: 'approved explicitly',
          approvedAt: DateTime.now(),
        ),
      );

      expect(captured, hasLength(2));
      for (final request in captured) {
        expect(request, isA<http.AbortableRequest>());
        expect(request.followRedirects, isFalse);
        expect(request.url.host, 'generativelanguage.googleapis.com');
        expect(request.headers['x-goog-api-key'], credentials.apiKey);
      }
      expect(captured.map((request) => request.method), ['GET', 'POST']);
    });

    test('Gemini response-limit failure aborts the in-flight HTTP request', () async {
      final credentials = _FakeGeminiCredentials(enabled: true);
      final abortObserved = Completer<void>();
      final client = _ChunkedGeminiClient((request) async {
        expect(request, isA<http.AbortableRequest>());
        final abortable = request as http.AbortableRequest;
        abortable.abortTrigger!.then((_) {
          if (!abortObserved.isCompleted) abortObserved.complete();
        });
        return http.StreamedResponse(
          Stream<List<int>>.fromIterable([
            List<int>.filled(128 * 1024, 65),
            List<int>.filled(128 * 1024 + 1, 66),
          ]),
          200,
        );
      });
      final service = GeminiService(
        secureStore: credentials,
        replayRegistry: GeminiConsentReplayRegistry(),
        client: client,
      );
      addTearDown(service.close);

      await expectLater(
        service.validateKeyAndListModels(
          consent: GeminiValidationConsent(
            requestId: 'abort-on-overflow',
            approvedAt: DateTime.now(),
          ),
        ),
        throwsA(isA<StateError>()),
      );
      await abortObserved.future.timeout(const Duration(seconds: 1));
    });

    test('cloud API error bodies are discarded and never copied to journal records', () async {
      final directory =
          await Directory.systemTemp.createTemp('noryx-gemini-error-body-');
      addTearDown(() async {
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
      });
      final journal = RuntimeJournal.forTesting(directory);
      await journal.initialize();
      final credentials = _FakeGeminiCredentials(enabled: true);
      final service = GeminiService(
        secureStore: credentials,
        journal: journal,
        replayRegistry: GeminiConsentReplayRegistry(),
        client: _ChunkedGeminiClient((_) async {
          final privateErrorBytes =
              List<int>.from('private-server-error-echo-1234'.codeUnits)..add(0xff);
          return http.StreamedResponse(
            Stream<List<int>>.value(privateErrorBytes),
            403,
          );
        }),
      );
      addTearDown(service.close);

      await expectLater(
        service.generate(
          consent: CloudConsentGrant(
            taskId: 'private-error-body',
            exactText: 'approved prompt',
            reason: 'approved explicitly',
            approvedAt: DateTime.now(),
          ),
        ),
        throwsA(isA<StateError>()),
      );
      final records = await journal.readRecent(maxLines: 20);
      expect(records, contains('gemini_request_failed'));
      expect(records, isNot(contains('private-server-error-echo-1234')));
    });

    test(
      'consumed consent IDs expire from the bounded replay registry',
      () async {
        final credentials = _FakeGeminiCredentials(enabled: true);
        var now = DateTime.now();
        var requests = 0;
        final service = GeminiService(
          secureStore: credentials,
          clock: () => now,
          replayRegistry: GeminiConsentReplayRegistry(),
          client: MockClient((_) async {
            requests++;
            return http.Response(
              '{"candidates":[{"content":{"parts":[{"text":"ok"}]}}]}',
              200,
            );
          }),
        );
        addTearDown(service.close);

        CloudConsentGrant grant(DateTime time) => CloudConsentGrant(
              taskId: 'reusable-test-id',
              exactText: 'small approved payload',
              reason: 'explicit user approval',
              approvedAt: time,
            );

        await service.generate(consent: grant(now));
        await expectLater(
          service.generate(consent: grant(now)),
          throwsA(isA<StateError>()),
        );
        now = now.add(const Duration(minutes: 3));
        await service.generate(consent: grant(now));
        expect(requests, 2);
      },
    );
  });
}

class _ChunkedGeminiClient extends http.BaseClient {
  _ChunkedGeminiClient(this._handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
      _handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _handler(request);

  @override
  void close() {}
}

class _FakeGeminiCredentials implements GeminiCredentialStore {
  _FakeGeminiCredentials({required this.enabled, List<bool>? enabledReads})
      : _enabledReads = enabledReads ?? <bool>[];

  String apiKey = 'test-gemini-api-key-never-real';
  bool enabled;
  final List<bool> _enabledReads;
  String model = 'test-model';

  @override
  Future<void> deleteGeminiKey() async { apiKey = ''; }
  @override
  Future<void> deleteGeminiModel() async {
    model = '';
  }
  @override
  Future<bool> isGeminiEnabled() async => _enabledReads.isNotEmpty ? _enabledReads.removeAt(0) : enabled;
  @override
  Future<String?> readGeminiKey() async => apiKey;
  @override
  Future<String> readGeminiModel() async => model;
  @override
  Future<void> saveGeminiKey(String value) async { apiKey = value; }
  @override
  Future<void> saveGeminiModel(String value) async {
    model = value;
  }
  @override
  Future<void> setGeminiEnabled(bool value) async {
    enabled = value;
  }
}
