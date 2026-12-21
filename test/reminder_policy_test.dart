import 'package:flutter_test/flutter_test.dart';
import 'package:noryx_mobile/core/models/reminder_policy.dart';

void main() {
  final now = DateTime.utc(2026, 12, 20, 12);

  group('ReminderInputPolicy', () {
    test('preserves a future deadline during native schedule recovery', () {
      final deadline = now.add(const Duration(minutes: 10));
      expect(
        ReminderInputPolicy.fireAtForRecovery(originalFireAt: deadline, now: now),
        deadline,
      );
    });

    test('moves an overdue or near-due deadline into a safe recovery window', () {
      final recovered = ReminderInputPolicy.fireAtForRecovery(
        originalFireAt: now.subtract(const Duration(minutes: 2)),
        now: now,
      );
      expect(recovered, now.add(ReminderInputPolicy.recoveryLeadTime));
      expect(recovered.isAfter(now.add(ReminderInputPolicy.minimumLeadTime)), isTrue);
    });

    test('accepts a bounded future reminder', () {
      expect(
        () => ReminderInputPolicy.validate(
          title: 'Study',
          body: 'Prepare notes',
          fireAt: now.add(const Duration(minutes: 5)),
          now: now,
        ),
        returnsNormally,
      );
    });

    test('rejects an empty or whitespace-only title', () {
      expect(
        () => ReminderInputPolicy.validate(
          title: '  ', body: '', fireAt: now.add(const Duration(minutes: 1)), now: now,
        ),
        throwsArgumentError,
      );
    });

    test('rejects a title over 160 characters', () {
      expect(
        () => ReminderInputPolicy.validate(
          title: List.filled(161, 'x').join(), body: '', fireAt: now.add(const Duration(minutes: 1)), now: now,
        ),
        throwsArgumentError,
      );
    });

    test('accepts a title exactly at its 160-character limit', () {
      expect(
        () => ReminderInputPolicy.validate(
          title: List.filled(160, 'x').join(), body: '', fireAt: now.add(const Duration(minutes: 1)), now: now,
        ),
        returnsNormally,
      );
    });

    test('rejects reminder details over 2000 characters', () {
      expect(
        () => ReminderInputPolicy.validate(
          title: 'Study', body: List.filled(2001, 'x').join(), fireAt: now.add(const Duration(minutes: 1)), now: now,
        ),
        throwsArgumentError,
      );
    });

    test('rejects times within the five-second scheduling margin', () {
      expect(
        () => ReminderInputPolicy.validate(
          title: 'Study', body: '', fireAt: now.add(const Duration(seconds: 5)), now: now,
        ),
        throwsArgumentError,
      );
    });

    test('rejects reminders beyond the supported ten-year horizon', () {
      expect(
        () => ReminderInputPolicy.validate(
          title: 'Study',
          body: '',
          fireAt: now.add(ReminderInputPolicy.maximumHorizon + const Duration(seconds: 1)),
          now: now,
        ),
        throwsArgumentError,
      );
    });
  });
}
