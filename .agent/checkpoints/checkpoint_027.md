# Checkpoint 027 — M008.1 durable reminder recovery

**Project:** NORYX Mobile (`com.noryx.mobile`)
**Checkpoint date:** 2026-12-20
**Branch at checkpoint creation:** `master`
**Starting source commit:** `bea9313` (recovered M007.4 ZIP baseline; previous historical Git commits were not present in the source archive)
**Milestone:** M008.1 source implementation

## Implemented

- Added Dart and Android native reminder bounds and scheduling time policy.
- Added a bounded app-private native SharedPreferences reminder ledger with persist-before-arm semantics, rollback of pending and terminal state on scheduling failure, and bounded terminal outcomes.
- Added immutable ID-keyed alarm PendingIntents and `setAndAllowWhileIdle`; no exact-alarm permission.
- Added a narrowly registered, `RECEIVE_BOOT_COMPLETED`-protected reminder boot receiver. It re-arms reminders only and does not start microphone or assistant components.
- Added distinction between reminders missed while the phone was powered off and ordinary overdue alarms re-armed on normal app resume.
- Added SQLite scheduled-row reconciliation on Reminders screen load to repair interruption between DB insert and native scheduling and recover alarm registrations lost after process/force-stop.
- Changed receiver delivery ordering so notification posting happens before a `fired` terminal commit; stable notification ID allows retry replacement. Disabled Android notifications become `blocked`.
- Added native-to-SQLite terminal status sync with DB transaction before native acknowledgment.
- Added `.agent` recovery updates, feature documentation and source-contract assertions.

## Source files changed/added

- `android/app/src/main/AndroidManifest.xml`
- `android/app/src/main/kotlin/com/noryx/mobile/MainActivity.kt`
- `android/app/src/main/kotlin/com/noryx/mobile/NoryxReminderReceiver.kt`
- `android/app/src/main/kotlin/com/noryx/mobile/NoryxReminderBootReceiver.kt`
- `android/app/src/main/kotlin/com/noryx/mobile/ReminderRules.kt`
- `android/app/src/main/kotlin/com/noryx/mobile/ReminderScheduler.kt`
- `lib/core/models/reminder_policy.dart`
- `lib/core/services/android_bridge.dart`
- `lib/core/services/reminder_service.dart`
- `lib/core/storage/noryx_database.dart`
- `lib/features/reminders/reminders_screen.dart`
- `test/reminder_policy_test.dart`
- Kotlin fake API/JSON facades and reminder smoke runners under `tooling/`
- `tooling/verify_workspace.py`
- M008.1 feature documentation and recovery files.

## Verification already run

- `bash tooling/check_kotlin_reminder_syntax.sh`: PASS. Nine pure reminder-rule assertions and 29 scheduler/receiver lifecycle assertions execute against test-only in-memory Android/JSON facades; native reminder rules/scheduler/receivers compile against those facades.

## Verification still required

- Re-run static workspace checker, package utility tests, Python syntax, XML/JSON/YAML/import checks, service Kotlin facade compile, reminder Kotlin facade/behavior harness, shell syntax and `git diff --check` after the final docs/checker updates.
- Commit all source and recovery changes.
- Package cumulative M008.1 ZIP and detached SHA-256; independently extract and rerun checks.
- Execute all 156 Dart tests with Flutter/Dart.
- Run Android Gradle/AAPT build, create APK, ADB install and realme device acceptance including reboot, force-stop, Doze and notification-disabled paths.

## Environment and limitations

Flutter, Dart, Android SDK/android.jar, Gradle executable, ADB, PowerShell and physical realme handset are unavailable. The JVM harness uses deliberately minimal test facades and is not an Android framework build or OEM-runtime test. All 156 Dart test declarations are NOT RUN. No APK or physical-device result exists. Alarm delivery is inexact and may be deferred by Android power policy.

## Exact next action

Finish/re-run all source-only checks, update final state metadata, commit the M008.1 source, package and independently accept the cumulative source ZIP, then hand off the Windows Flutter/Android/realme acceptance gate. Do not start owner speaker-verification work until the current source baseline is built and device-tested.
