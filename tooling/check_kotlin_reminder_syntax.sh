#!/usr/bin/env sh
# Compiles reminder scheduler/receiver sources against test-only Android API facades,
# then executes the pure reminder validation/identity smoke tests.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if ! command -v kotlinc >/dev/null 2>&1 || ! command -v java >/dev/null 2>&1; then
  echo "BLOCKED: kotlinc and java are required." >&2
  exit 2
fi
TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/noryx-reminder-kotlin.XXXXXX")
trap 'rm -rf "$TMP_DIR"' EXIT HUP INT TERM
set -- "$ROOT"/tooling/kotlin_syntax_stubs/*.kt
kotlinc -nowarn "$@" \
  "$ROOT/android/app/src/main/kotlin/com/noryx/mobile/ReminderRules.kt" \
  "$ROOT/android/app/src/main/kotlin/com/noryx/mobile/ReminderScheduler.kt" \
  "$ROOT/android/app/src/main/kotlin/com/noryx/mobile/NoryxReminderReceiver.kt" \
  "$ROOT/android/app/src/main/kotlin/com/noryx/mobile/NoryxReminderBootReceiver.kt" \
  -d "$TMP_DIR/noryx-reminders.jar"
kotlinc -nowarn \
  "$ROOT/android/app/src/main/kotlin/com/noryx/mobile/ReminderRules.kt" \
  "$ROOT/tooling/reminder_rules_smoke.kt" \
  -include-runtime -d "$TMP_DIR/reminder-rules-smoke.jar"
java -jar "$TMP_DIR/reminder-rules-smoke.jar"
kotlinc -nowarn "$@" \
  "$ROOT/android/app/src/main/kotlin/com/noryx/mobile/ReminderRules.kt" \
  "$ROOT/android/app/src/main/kotlin/com/noryx/mobile/ReminderScheduler.kt" \
  "$ROOT/android/app/src/main/kotlin/com/noryx/mobile/NoryxReminderReceiver.kt" \
  "$ROOT/android/app/src/main/kotlin/com/noryx/mobile/NoryxReminderBootReceiver.kt" \
  "$ROOT/tooling/reminder_scheduler_smoke.kt" \
  -include-runtime -d "$TMP_DIR/reminder-scheduler-smoke.jar"
java -jar "$TMP_DIR/reminder-scheduler-smoke.jar"
echo "PASS: reminder scheduler and receivers compile against test-only Android API facades."
echo "LIMIT: This is not an Android SDK/AGP/manifest or runtime build."
