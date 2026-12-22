# NORYX Mobile — Authoritative Project State

**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Canonical Workspace:** `E:\noryx\NORYX_WORK\canonical`  
**Git Branch:** `integration/m0102-m017-completion`  
**Updated:** 2026-12-22T21:25+05:30

## Verified Host & Build Status (v8)

- `flutter analyze --no-fatal-infos`: **0 errors, 0 warnings** (20 info lints — 2 fewer than v7)
- `flutter test`: **180/180 passed** (includes new `v8_runtime_fixes_test.dart` & `v8_ui_smoke_test.dart` proving corrupt `bad base-64` recovery, immediate `ModelsScreen` render, no phone-width overflow, and GPU `NoryxHoloEntity` `TickerMode` pause)
- `app-release.apk` (v8, full release with `NoryxAccessibilityService` + `CALL_PHONE` + `USE_FULL_SCREEN_INTENT` + `com.vibeflow.music_player` `<queries>`): `127,546,409` B (`arm64-v8a`) · `v2+v3` RSA-4096 verified · 16 KB `zipalign=0` · SHA-256 `a43369832eb2cbbadee54bf9d7759aff7b7abe627e49b01bc730c85d2bc94f1c`
- `app-diagnostic-no-accessibility.apk` (v8, ready for `adb install -r`): `128,093,063` B (`arm64-v8a`) · `v2+v3` RSA-4096 verified · 16 KB `zipalign=0` · SHA-256 `3d3d7c9da7262e044bc9ac7dd5f3b97a8b95a946417aa78a04ec42fd3438d7d4`
- **Physical device:** `e5faa267` (`realme RMX3853`) was **not connected** during v8 build/verification (`adb devices -l` empty). v5 (`d99bb8c`) was the last live-verified build on device. Install v8 via `adb install -r` once USB is reconnected and run `dumpsys gfxinfo com.noryx.mobile` + live Model Manager + voice command checks.

## Root Causes Fixed in v8

1. **Model Screen infinite spinner & models failing to load (`local_runtime_preferences.dart`, `secure_store.dart`, `models_screen.dart`, `model_store.dart`):**
   - Root cause verified in RMX3853 `task-995.log` (`E FlutterSecureStorage: java.lang.IllegalArgumentException: bad base-64`): unhandled `PlatformException` left `ModelsScreen._config == null`, trapping the UI on a full-screen `CircularProgressIndicator()`, and broke `_findAsrModel()`, `_findTtsModel()`, and `ChatScreen`.
   - Added per-key corrupt-entry recovery + in-memory cache in `LocalRuntimePreferences` (deletes ONLY the unreadable non-secret preference key, preserves healthy keys, surfaces recovery warning banner). Fail-closed safe reads added in `SecureStore`.
   - `ModelsScreen` now initializes default `LocalRuntimeConfig()`, renders immediately with top progress bar & error banner, applies 5s timeout on `getDeviceInfo()`, auto-reconnects installed non-LLM roles (and LLMs only when storage recovery occurred so manual Disconnect stays respected), updates outdated role notes, and fixes a 25 px `LOCAL INFERENCE POLICY` header overflow caught by widget testing.
   - `ModelStore.listFiles()` no longer re-SHA-256-hashes the KWS pack on every screen open (strict full SHA-256 remains enforced on imports, inspection, `acquireKwsPackLease()`, and `LocalLlmService.load()`), and `verifyImportedFile()` / download SHA-256 hashing now run in `Isolate.run(...)`.
2. **Severe app lag (`noryx_holo_entity.dart`, `noryx_app.dart`, `home_screen.dart`, `wake_overlay_screen.dart`, `security_screen.dart`):**
   - Replaced the `384×384` CPU pixel loop (`147,456` px `math.exp`/`math.pow` + `589 KB` `decodeImageFromPixels` every 34 ms on UI isolate) with a pure GPU-accelerated `CustomPainter` using cached `RadialGradient` shaders + preallocated `Float32List` buffers + additive `canvas.drawRawPoints` inside a `RepaintBoundary` (zero `setState` per frame, zero per-frame allocations, crisp native DPI).
   - Automatic `Ticker` pause when inactive, covered by another route (`noryxRouteObserver`), in an inactive `IndexedStack` tab (`TickerMode` in `noryx_app.dart`), or backgrounded (`WidgetsBindingObserver`).
   - Direct `stateListenable` / `energyListenable` binding removes 10 Hz widget rebuilds.
   - Fixed duplicate `WakeOverlayScreen` push in `noryx_app.dart` and ensured `overlayOpen` resets on `dispose()` (including Android Back button).
   - Cached `_speakerStatus` future in `SecurityScreen` instead of invoking native `MethodChannel` inside `build()`.
   - Updated outdated capability summary labels in `DiagnosticsScreen`.
3. **Voice listening & command response bugs (`noryx_voice_assistant_service.dart`, `noryx_tts_service.dart`, `android_bridge.dart`, `MainActivity.kt`, `action_router.dart`, `owner_voice_service.dart`):**
   - Fixed `captureSingleUtterance()` when already armed (`_activeSampleCallback` now feeds `stopOnSilence` and early finish).
   - Fixed unarmed `captureSingleUtterance()` silently hanging 6 seconds on `CAPTURE_STOP_IN_PROGRESS` / `PREVIOUS_CAPTURE_STOP_UNCONFIRMED` (now handles `error` + `onError` events immediately and retries cleanly with a fresh `captureId`).
   - Fixed armed `_onAudioEvent` silently swallowing native `type == 'error'` events, raised KWS headroom (`maxOutstandingFrames: 12`), and gated `triggerManualWakeTurn()` on runtime mic + notification permissions.
   - Added reusable warm Whisper isolate (`_WarmWhisperWorker`) with 45-second idle auto-unload + immediate unload on memory pressure / background (when unarmed).
   - Switched neural TTS IPC to packed PCM16 `Uint8List` (`playPcm16` decoded off UI thread in `MainActivity.kt`) and added timeouts (20s synth / 18s playback / 15s Dart + 14s Kotlin offline TTS) so `isSpeaking` can never lock `true`.
   - Fixed `normalizeSpokenCommand()` to strip Whisper verb commas via `replaceFirstMapped` (`"Play, Kesariya."` → `"Play Kesariya"`) and added Hinglish torch phrases (`"torch jalao"`, `"flashlight band karo"`).
   - Improved `OwnerVoiceService.verifyAudio()` missing-model message.

## Honest Remaining Gaps

- **v8 NOT yet device-verified on RMX3853** (USB disconnected during build/packaging).
- **SpinWave auto-play:** Needs a `MEDIA_PLAY_FROM_SEARCH` intent receiver added inside `C:\music` (separate project, not modified here).
- **Hardware-DSP hotword:** Stock Android 16 / ColorOS still restricts always-off DSP hotword to privileged `ROLE_ASSISTANT` apps; NORYX uses a user-armed foreground KWS service.
- **No official Marathi Piper TTS** in `sherpa-onnx` yet (device offline voice handles Devanagari fallback if installed on the phone).
- **Dual SQLite DBs & Gmail OAuth:** `noryx_local.db` and `noryx_workspace.db` remain separate; Gmail OAuth awaits user's Google Cloud Android OAuth client ID.
