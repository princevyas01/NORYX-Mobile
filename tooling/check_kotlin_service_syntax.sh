#!/usr/bin/env sh
# Compiles the microphone service and stream bridge against deliberately small
# test-only API facades. This checks Kotlin syntax and internal type consistency;
# it is NOT a substitute for an Android SDK/AGP/Flutter build.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if ! command -v kotlinc >/dev/null 2>&1; then
  echo "BLOCKED: kotlinc is not installed." >&2
  exit 2
fi
TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/noryx-kotlin-syntax.XXXXXX")
trap 'rm -rf "$TMP_DIR"' EXIT HUP INT TERM
set -- "$ROOT"/tooling/kotlin_syntax_stubs/*.kt
kotlinc -nowarn "$@" \
  "$ROOT/android/app/src/main/kotlin/com/noryx/mobile/VoiceCaptureService.kt" \
  "$ROOT/android/app/src/main/kotlin/com/noryx/mobile/VoiceAudioStream.kt" \
  -d "$TMP_DIR/noryx-m006-native.jar"
echo "PASS: Kotlin service/stream sources compile against test-only Android/Flutter API facades."
echo "LIMIT: This does not validate Android SDK signatures, manifest linking, AGP, plugins, or device runtime."
