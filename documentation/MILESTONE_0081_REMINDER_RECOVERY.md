# Milestone M008.1 — Durable reminder recovery

**Scope:** user-created local reminders only. This is a source implementation and JVM-facade-tested milestone, not Android device acceptance.

## Behaviour

- Flutter validates reminder titles (1–160 characters), details (0–2,000 characters), a >5-second lead time and a maximum 10-year scheduling horizon. Android applies matching title/body/horizon limits and requires a >5-second lead time.
- SQLite remains the user-facing record of reminders. A bounded native `SharedPreferences` ledger stores pending alarm payloads and bounded terminal outcomes so the alarm receiver can operate without loading the Flutter engine.
- Native scheduling persists the ledger before arming an immutable, ID-keyed explicit `PendingIntent`. Scheduling the same ID updates the existing alarm. A failed alarm registration restores both the previous pending record and the previous terminal state.
- Android receives `BOOT_COMPLETED` through a separately permission-protected receiver. It only restores reminder alarms. It never starts the microphone, voice diagnostic or assistant foreground service. A durable boot-recovery marker survives a failed boot pass (for example, a full terminal ledger); foreground reconciliation first syncs and acknowledges old outcomes, then retries missed-deadline classification before re-registering SQLite rows. `Settings.Global.BOOT_COUNT` provides a secondary reboot detector when the package was force-stopped and the broadcast could not run; it is read-only and the implementation falls back to the boot receiver marker if the setting is unavailable.
- Alarms use `AlarmManager.setAndAllowWhileIdle()` rather than exact alarms. This intentionally avoids requesting `SCHEDULE_EXACT_ALARM`, but Android may defer delivery because the API is inexact and subject to power-management policy. This must be made clear in product copy; it is not a precision alarm-clock contract.
- When a device rebooted after a reminder's deadline elapsed, that reminder becomes `missed` rather than causing a burst of stale notifications.
- Normal Activity resume re-arms due pending reminders without misclassifying ordinary inexact-alarm delay as a missed reminder.
- Opening the Reminders screen reconciles SQLite's still-scheduled rows back into the idempotent native scheduler. This repairs the crash window between SQLite insert and native alarm registration and can recover alarms lost on a force-stop.
- The broadcast receiver reads the notification payload from the private ledger, not caller-controlled extras. It posts the notification before marking the reminder `fired`. If the process dies between posting and terminal commit, the stable notification ID lets a retried notification replace the previous notification rather than create a second visible entry. Receiver exceptions leave the pending ledger record available for Activity/Reminders reconciliation instead of crashing the broadcast process.
- Terminal-capacity checks occur before pending-state removal or volatile alarm cancellation. Native ledger commits precede alarm cancellation so failed persistence leaves a retryable alarm. Malformed or over-capacity persisted ledger records fail closed rather than being silently truncated or dropped. Cancelled SQLite IDs are swept in bounded batches to remove any alarm left behind by a platform-channel failure after native scheduling.
- If Android notification delivery is disabled at app or notification-channel level, the reminder becomes `blocked` and is shown as such in the Reminders screen instead of falsely reporting delivery.
- Terminal outcomes (`fired`, `missed`, `cancelled`, `blocked`) are imported into SQLite in a transaction before the native ledger entries are acknowledged. If the DB transaction fails, native outcomes remain available for retry.

## Changed source areas

- `android/app/src/main/AndroidManifest.xml`
- `android/app/src/main/kotlin/com/noryx/mobile/ReminderRules.kt`
- `android/app/src/main/kotlin/com/noryx/mobile/ReminderScheduler.kt`
- `android/app/src/main/kotlin/com/noryx/mobile/NoryxReminderReceiver.kt`
- `android/app/src/main/kotlin/com/noryx/mobile/NoryxReminderBootReceiver.kt`
- `android/app/src/main/kotlin/com/noryx/mobile/MainActivity.kt`
- `lib/core/models/reminder_policy.dart`
- `lib/core/services/reminder_service.dart`
- `lib/core/services/android_bridge.dart`
- `lib/core/storage/noryx_database.dart`
- `lib/features/reminders/reminders_screen.dart`
- `test/reminder_policy_test.dart`
- `tooling/check_kotlin_reminder_syntax.sh` plus explicitly test-only Kotlin Android/JSON facades and smoke runners.

## Verification boundary

The source workspace checker, package utility tests, XML/JSON/YAML parsing, source import checks and Kotlin syntax/lifecycle harness are run in this authoring environment. The Kotlin reminder harness tests the scheduler and broadcast receiver against in-memory fake Android APIs and a small test-only JSON implementation. It does **not** reproduce AlarmManager, SharedPreferences durability, notification permission behavior, Android manifest merging, Gradle, Doze, OEM restrictions or physical restart semantics.

Nine new Dart test declarations cover validation and recovery deadline normalization; overall the source declares 156 Dart tests. They are declarations only until executed with Flutter/Dart. The JVM fake-platform harness now executes 9 reminder-rule assertions and 48 scheduler/receiver lifecycle assertions, including full-ledger rollback, deferred boot recovery, immutable terminal IDs and corrupt-ledger fail-closed behavior. These are not Android runtime tests. Flutter/Pub/Dart, Android SDK/Gradle, ADB and the physical realme device remain unavailable here. No APK or device test is claimed. Windows build and realme acceptance remains a hard gate.

## External technical basis

- Android exposes read-only `Settings.Global.BOOT_COUNT` from API 24; NORYX uses the default-value `getInt` overload and falls back to the boot receiver marker when unavailable. See the [Android Settings.Global reference](https://developer.android.com/reference/android/provider/Settings.Global#BOOT_COUNT).
- Android recommends `setAndAllowWhileIdle()` for user-specified events that should happen after a time while the device may be idle, when exact timing is not required. Inexact alarms can be deferred, and Android 12+ documents timing windows under power-saving restrictions: <https://developer.android.com/develop/background-work/services/alarms>.
- Android clears AlarmManager registrations at shutdown; the documented restart pattern declares `RECEIVE_BOOT_COMPLETED` and re-registers user alarms after `ACTION_BOOT_COMPLETED`: <https://developer.android.com/develop/background-work/services/alarms>.
- Android documents `ACTION_BOOT_COMPLETED` as protected and requires `RECEIVE_BOOT_COMPLETED` to receive it: <https://developer.android.com/reference/android/content/Intent#ACTION_BOOT_COMPLETED> and <https://developer.android.com/reference/android/Manifest.permission#RECEIVE_BOOT_COMPLETED>.
