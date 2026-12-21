import 'dart:math';

import '../models/reminder_policy.dart';
import '../storage/noryx_database.dart';
import 'android_bridge.dart';

class ReminderService {
  ReminderService({AndroidBridge? bridge}) : _bridge = bridge ?? AndroidBridge();

  final AndroidBridge _bridge;
  final _database = NoryxDatabase.instance;

  Future<String> create({
    required String title,
    required String body,
    required DateTime fireAt,
  }) async {
    final normalizedTitle = title.trim();
    final now = DateTime.now();
    ReminderInputPolicy.validate(
      title: normalizedTitle,
      body: body,
      fireAt: fireAt,
      now: now,
    );

    final id =
        '${now.microsecondsSinceEpoch}_${Random.secure().nextInt(1 << 32)}';
    await _database.saveReminder(
      id: id,
      title: normalizedTitle,
      body: body,
      fireAt: fireAt,
    );
    try {
      await _bridge.scheduleReminder(
        id: id,
        title: normalizedTitle,
        body: body,
        fireAt: fireAt,
      );
    } catch (_) {
      // The native side may have scheduled successfully just before a channel
      // failure surfaced. Best-effort cancellation prevents an orphaned alarm.
      try {
        await _bridge.cancelReminder(id);
      } catch (_) {
        // A later local reconciliation can still recover the terminal state.
      }
      await _database.cancelReminder(id);
      rethrow;
    }
    return id;
  }

  Future<void> cancel(String id) async {
    await _bridge.cancelReminder(id);
    await _database.cancelReminder(id);
  }

  /// Imports native alarm outcomes into SQLite before acknowledging the ledger.
  /// If the database transaction fails, native states remain available for retry.
  Future<void> syncTerminalStates() async {
    final states = await _bridge.getReminderTerminalStates();
    if (states.isEmpty) return;
    await _database.reconcileReminderStatuses(states);
    await _bridge.acknowledgeReminderTerminalStates(states.keys.toList());
  }

  Future<List<Map<String, Object?>>> list() async {
    await syncTerminalStates();

    // A BOOT_COMPLETED reconciliation can remain pending if the native terminal
    // ledger is full. Import and acknowledge existing outcomes first, then retry
    // the boot classification before re-registering any SQLite rows.
    await _bridge.reschedulePendingReminders();

    // A platform-channel failure can occur after the native scheduler commits an
    // alarm. create() marks its SQLite row cancelled and best-effort cancels the
    // alarm. Sweep all cancelled IDs so a failed best-effort cancellation cannot
    // leave an orphan alarm that might later display a ghost reminder.
    final cancelledIds = await _database.listCancelledReminderIds();
    for (final id in cancelledIds) {
      await _bridge.cancelReminder(id);
    }
    await syncTerminalStates();

    // SQLite is the source of truth for reminders the user created. If Android
    // cleared AlarmManager registrations after a force-stop or the process died
    // between the database insert and native scheduling, re-submit every still
    // scheduled row. Native scheduling is keyed by reminder ID and idempotent.
    final scheduled = await _database.listScheduledReminders();
    final now = DateTime.now();
    for (final row in scheduled) {
      final fireAt = ReminderInputPolicy.fireAtForRecovery(
        originalFireAt: DateTime.fromMillisecondsSinceEpoch(row['fire_at'] as int),
        now: now,
      );
      await _bridge.scheduleReminder(
        id: row['id'] as String,
        title: row['title'] as String,
        body: row['body'] as String,
        fireAt: fireAt,
      );
    }

    // Close the race with an alarm firing while the previous SQLite snapshot
    // was being re-registered. A terminal native state is imported before UI
    // returns, and schedule() refuses to reactivate an ID already terminal.
    await syncTerminalStates();
    return _database.listReminders();
  }
}
