RESUME EXISTING PROJECT IN AGENTIC EXECUTION MODE.

This project was previously being developed in another conversation.

Do not restart the project or repeat completed work.

CURRENT CHECKPOINT:
- Canonical workspace: E:\noryx\NORYX_WORK\canonical
- Branch: integration/m0102-m017-completion
- Latest release version: v8 (code + tests + build verified; awaiting USB reconnect for device verification)
- Delivery folder: E:\noryx\NORYX_FINAL\
- Latest artifacts:
  - artifacts/app-release.apk (v8, 127,546,409 B, SHA-256 a43369832eb2cbbadee54bf9d7759aff7b7abe627e49b01bc730c85d2bc94f1c)
  - artifacts/app-diagnostic-no-accessibility.apk (v8, 128,093,063 B, SHA-256 3d3d7c9da7262e044bc9ac7dd5f3b97a8b95a946417aa78a04ec42fd3438d7d4)

VERIFIED STATUS:
- flutter analyze --no-fatal-infos: 0 errors, 0 warnings (20 info lints).
- flutter test: 180/180 passed (including v8_runtime_fixes_test.dart and v8_ui_smoke_test.dart).
- Both arm64 APKs verified: apksigner v2+v3 true, zipalign -c -P 16 4 = 0, release hasAccessibilityService=1, diagnostic hasAccessibilityService=0.
- Fixed in v8: FlutterSecureStorage bad base-64 recovery + instant non-blocking ModelsScreen + isolate SHA-256; pure GPU NoryxHoloEntity + TickerMode/RouteAware/lifecycle pausing + duplicate WakeOverlayScreen fix + SecurityScreen Future cache; voice capture error/retry handling + armed stopOnSilence + warm 45s-idle Whisper worker + PCM16 TTS IPC with timeouts + replaceFirstMapped verb-comma fix.
- Physical device e5faa267 (realme RMX3853) was disconnected during v8 packaging; v5 (d99bb8c) was the last live-verified build on device.

EXACT NEXT ACTIONS:
1. When RMX3853 is reconnected via USB, install v8 via `adb install -r` (never uninstall/wipe user data).
2. Capture `logcat` (verify zero `FlutterSecureStorage` crash/hang, zero `FATAL`/`SIGABRT`), open Model Manager, verify instant render + downloads/connects, run `dumpsys gfxinfo com.noryx.mobile` to verify smooth 60 FPS frame times, and test live voice listening/TTS/Quick Contacts call confirmation.
3. If the user approves editing C:\music (SpinWave), add a MEDIA_PLAY_FROM_SEARCH intent receiver there so specific songs auto-start on arrival.
