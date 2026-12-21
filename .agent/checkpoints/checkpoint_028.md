# Checkpoint 028 — M008.1 reminder recovery hardening follow-up

**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Checkpoint date:** 2026-12-20  
**Branch:** `master` (source ZIP does not include historical `.git`)  
**Previous checkpoint:** `.agent/checkpoints/checkpoint_027.md`  
**Milestone:** M008.1 source hardening follow-up

## Additional findings and repairs

1. Fixed a terminal-capacity guard that previously inserted the new entry before checking capacity. The guard now checks capacity before mutating the map.
2. Reordered reminder cancellation and delivery completion so a terminal state is durably committed before the AlarmManager PendingIntent is cancelled. A failed persistence operation leaves the original alarm and pending record available for retry.
3. Added a persistent `boot_recovery_pending` marker. If `BOOT_COMPLETED` cannot classify overdue reminders because the terminal ledger is full, foreground Reminders reconciliation syncs/acknowledges older outcomes and retries boot classification before rebuilding alarms.
4. Added a native bridge operation to retry pending reminder reconciliation from Flutter.
5. Added a bounded sweep of SQLite `cancelled` IDs. This repairs the case where native scheduling completed but the Flutter method channel reported an error before the best-effort native cancellation completed.
6. Made the broadcast receiver catch delivery/ledger exceptions and preserve the pending record for retry instead of allowing an exception to crash the broadcast process. Missing notification channels fail closed.
7. Made pending and terminal JSON ledger parsing fail closed for invalid records and over-capacity stores. The scheduler no longer silently skips malformed records or truncates valid state.
8. Added regression assertions for failed persistence ordering, full-ledger deferred boot recovery, terminal-ID non-reactivation and corrupt-ledger preservation.
9. Added a read-only `Settings.Global.BOOT_COUNT` fallback so foreground resume detects a reboot even if the force-stopped app did not receive `BOOT_COMPLETED`. The stored boot count updates only after missed-deadline reconciliation commits.

## Files changed in this follow-up

- `android/app/src/main/kotlin/com/noryx/mobile/ReminderScheduler.kt`
- `android/app/src/main/kotlin/com/noryx/mobile/NoryxReminderReceiver.kt`
- `android/app/src/main/kotlin/com/noryx/mobile/MainActivity.kt`
- `lib/core/services/android_bridge.dart`
- `lib/core/services/reminder_service.dart`
- `lib/core/storage/noryx_database.dart`
- `lib/core/models/reminder_policy.dart`
- `tooling/reminder_scheduler_smoke.kt`
- `tooling/verify_workspace.py`
- M008.1 documentation and recovery files.

## Verification

- Kotlin reminder rule smoke: 9 assertions PASS.
- Kotlin scheduler/receiver lifecycle smoke: 52 assertions PASS against test-only in-memory Android/JSON facades.
- Kotlin scheduler and receiver files compile against the same test-only facades. This is not Android SDK/AGP compilation.
- Final cumulative source checker, packager tests, Python AST, XML/JSON/YAML, imports, microphone-service facade compilation, shell syntax and clean extraction are pending final packaging pass.
- Total Dart declarations remain 156; NOT RUN because Flutter/Dart are absent.
- Android build/APK, ADB and physical realme device acceptance remain NOT RUN.

## Limitations

AlarmManager uses `setAndAllowWhileIdle`, which is inexact and subject to OS scheduling/idle restrictions. The fake harness cannot prove actual Android alarm delivery, SharedPreferences persistence, notification permission behavior, reboot dispatch, Doze, OEM background restrictions, Gradle packaging or physical restart behavior.

## Exact next action

Run final source-only checks, update build state and logs, commit M008.1, produce `NORYX_MOBILE_FLUTTER_MILESTONE_0081_REMINDER_RECOVERY.zip` with detached SHA-256, independently extract and verify it, then hand off the Windows Flutter/Android/realme acceptance gate.
