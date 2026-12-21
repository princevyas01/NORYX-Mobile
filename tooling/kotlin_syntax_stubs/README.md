# Kotlin syntax-check facades

These deliberately minimal classes let `kotlinc` type-check the NORYX microphone
foreground service and EventChannel bridge in an environment without the Android
SDK and Flutter embedding JARs.

Run from any directory:

```sh
./tooling/check_kotlin_service_syntax.sh
```

This is **not** an Android compilation. The facades only represent the method
signatures used by these two Kotlin source files. They can drift from the actual
SDK/plugin APIs; the authoritative verification remains a Gradle build against
the configured Android SDK and Flutter embedding, followed by device tests.

Do not ship these facade classes into the Android application. The script only
compiles them into a temporary JAR and removes the temporary directory.

The reminder harness extends these facades with an in-memory `SharedPreferences`,
`AlarmManager`, `PendingIntent`, `Settings.Global.BOOT_COUNT`, and minimal
`JSONObject` implementation. The Settings facade only simulates a boot counter
for tests; it is not an Android provider implementation. Run
`./tooling/check_kotlin_reminder_syntax.sh` to syntax-check the scheduler and
receivers and exercise the durable-ledger lifecycle, re-arming, boot-missed,
notification-denied, cancellation, post-notification terminal-state, ledger
capacity/corruption and force-stop reboot-detection paths.
These are JVM tests against fakes, not an Android framework or OEM test.
