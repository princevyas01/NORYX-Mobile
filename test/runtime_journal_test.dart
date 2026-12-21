import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/services/runtime_journal.dart';

void main() {
  group('RuntimeJournal', () {
    late Directory supportDirectory;
    late RuntimeJournal journal;

    setUp(() async {
      supportDirectory = await Directory.systemTemp.createTemp('noryx-journal-');
      journal = RuntimeJournal.forTesting(supportDirectory);
    });

    tearDown(() async {
      if (await supportDirectory.exists()) {
        await supportDirectory.delete(recursive: true);
      }
    });

    test('mandatory audit writes fail before initialization', () async {
      await expectLater(
        journal.recordRequired('action_authorized'),
        throwsA(isA<StateError>()),
      );
    });

    test('concurrent writes produce complete serialized JSONL records', () async {
      await journal.initialize();
      await Future.wait(
        List<Future<void>>.generate(
          100,
          (index) => journal.recordRequired(
            'concurrent_test',
            {'index': index},
          ),
        ),
      );

      final content = await journal.readRecent(maxLines: 500);
      final records = content
          .split('\n')
          .where((line) => line.isNotEmpty)
          .map((line) => jsonDecode(line) as Map<String, dynamic>)
          .toList();
      expect(records, hasLength(101));
      expect(records.first['event'], 'startup');
      final indexes = records
          .where((record) => record['event'] == 'concurrent_test')
          .map((record) => (record['details'] as Map<String, dynamic>)['index'])
          .toSet();
      expect(indexes, Set<int>.from(List<int>.generate(100, (index) => index)));
    });

    test('oversized records fail closed without poisoning later writes', () async {
      final bounded = RuntimeJournal.forTesting(
        supportDirectory,
        maximumActiveLogBytes: 512,
        maximumRecordBytes: 128,
      );
      await bounded.initialize();
      await expectLater(
        bounded.recordRequired('oversized', {'payload': List<String>.filled(512, 'x').join()}),
        throwsA(isA<StateError>()),
      );
      await bounded.recordRequired('after_failure', {'ok': true});

      final records = (await bounded.readRecent()).split('\n');
      expect(records.any((line) => line.contains('oversized')), isFalse);
      expect(records.any((line) => line.contains('after_failure')), isTrue);
    });

    test('rotation bounds active log and retains one previous segment', () async {
      final bounded = RuntimeJournal.forTesting(
        supportDirectory,
        maximumActiveLogBytes: 240,
        maximumRecordBytes: 180,
      );
      await bounded.initialize();
      for (var index = 0; index < 12; index++) {
        await bounded.recordRequired('rotation_test', {'index': index});
      }

      final directory = Directory('${supportDirectory.path}/noryx');
      final active = File('${directory.path}/runtime.jsonl');
      final previous = File('${directory.path}/runtime.previous.jsonl');
      expect(await active.exists(), isTrue);
      expect(await previous.exists(), isTrue);
      expect(await active.length(), lessThanOrEqualTo(240));
      expect(await previous.length(), lessThanOrEqualTo(240));
      final records = (await bounded.readRecent(maxLines: 500))
          .split('\n')
          .where((line) => line.isNotEmpty)
          .map((line) => jsonDecode(line) as Map<String, dynamic>)
          .toList();
      expect(records.last['details']['index'], 11);
      expect(records.length, lessThanOrEqualTo(24));
    });

    test('legacy oversized active log is compacted to complete bounded records', () async {
      final directory = Directory('${supportDirectory.path}/noryx');
      await directory.create(recursive: true);
      final active = File('${directory.path}/runtime.jsonl');
      final legacy = List<String>.generate(
        40,
        (index) => jsonEncode({
          'at': DateTime.utc(2026, 1, 1).toIso8601String(),
          'event': 'legacy',
          'details': {'index': index},
        }),
      ).join('\n');
      await active.writeAsString('$legacy\n');
      expect(await active.length(), greaterThan(240));

      final bounded = RuntimeJournal.forTesting(
        supportDirectory,
        maximumActiveLogBytes: 240,
        maximumRecordBytes: 180,
      );
      await bounded.initialize();

      final previous = File('${directory.path}/runtime.previous.jsonl');
      expect(await previous.length(), lessThanOrEqualTo(240));
      final lines = (await bounded.readRecent(maxLines: 20))
          .split('\n')
          .where((line) => line.isNotEmpty)
          .toList();
      final records = lines
          .map((line) => jsonDecode(line) as Map<String, dynamic>)
          .toList();
      expect(records.last['event'], 'startup');
      expect(records.any((record) => (record['details'] as Map?)?['index'] == 39), isTrue);
    });

    test(
      'legacy migration retains the first record when the tail offset is aligned',
      () async {
        final directory = Directory('${supportDirectory.path}/noryx');
        await directory.create(recursive: true);
        final active = File('${directory.path}/runtime.jsonl');
        final lines = List<String>.generate(
          6,
          (index) => jsonEncode({
            'at': DateTime.utc(2026, 1, 1).toIso8601String(),
            'event': 'aligned_tail',
            'details': {'index': index, 'padding': List<String>.filled(16, 'x').join()},
          }),
        );
        final rowBytes = utf8.encode('${lines.first}\n').length;
        expect(
          lines.every((line) => utf8.encode('$line\n').length == rowBytes),
          isTrue,
        );
        final maximumBytes = rowBytes * 2;
        await active.writeAsString('${lines.join('\n')}\n');

        final bounded = RuntimeJournal.forTesting(
          supportDirectory,
          maximumActiveLogBytes: maximumBytes,
          maximumRecordBytes: maximumBytes,
        );
        await bounded.initialize();

        final previous = File('${directory.path}/runtime.previous.jsonl');
        final retained = (await previous.readAsString())
            .split('\n')
            .where((line) => line.isNotEmpty)
            .map((line) => jsonDecode(line) as Map<String, dynamic>)
            .toList();
        expect(retained.map((record) => record['details']['index']), [4, 5]);
      },
    );

    test('recovery isolates an interrupted final append before writing startup', () async {
      final directory = Directory('${supportDirectory.path}/noryx');
      await directory.create(recursive: true);
      final active = File('${directory.path}/runtime.jsonl');
      await active.writeAsString('{"at":"partial","event":"cut_off"');

      await journal.initialize();
      await journal.recordRequired('after_recovery', {'ok': true});

      final records = (await journal.readRecent(maxLines: 20))
          .split('\n')
          .where((line) => line.isNotEmpty)
          .map((line) => jsonDecode(line) as Map<String, dynamic>)
          .toList();
      expect(records, hasLength(2));
      expect(records.first['event'], 'startup');
      expect(records.last['event'], 'after_recovery');
    });

    test('readRecent is bounded and returns the newest lines', () async {
      await journal.initialize();
      for (var index = 0; index < 25; index++) {
        await journal.recordRequired('line_test', {'index': index});
      }
      final content = await journal.readRecent(maxLines: 4);
      final records = content
          .split('\n')
          .where((line) => line.isNotEmpty)
          .map((line) => jsonDecode(line) as Map<String, dynamic>)
          .toList();
      expect(records, hasLength(4));
      expect(records.last['details']['index'], 24);
    });

    test('best-effort diagnostics never fail the operation that records them', () async {
      final bounded = RuntimeJournal.forTesting(
        supportDirectory,
        maximumActiveLogBytes: 512,
        maximumRecordBytes: 128,
      );
      await bounded.initialize();
      await expectLater(
        bounded.record('oversized_diagnostic', {'payload': List<String>.filled(512, 'x').join()}),
        completes,
      );
      await bounded.recordRequired('required_audit', {'ok': true});

      final records = (await bounded.readRecent()).split('\n');
      expect(records.any((line) => line.contains('oversized_diagnostic')), isFalse);
      expect(records.any((line) => line.contains('required_audit')), isTrue);
    });

    test('a failed record validation does not prevent later appends', () async {
      await journal.initialize();
      await expectLater(
        journal.recordRequired(' '),
        throwsA(isA<ArgumentError>()),
      );
      await journal.recordRequired('healthy_write');
      expect((await journal.readRecent()).contains('healthy_write'), isTrue);
    });
  });
}
