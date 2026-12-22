# NORYX Mobile — Authoritative Project State

**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Canonical Workspace:** `E:\noryx\NORYX_WORK\canonical`  
**Git Branch:** `integration/m0102-m017-completion`  
**Git Commit:** `ee48a1b`  
**Updated:** 2026-12-22T20:16+05:30

## Verified Host & Build Status (v7)

- `flutter analyze --no-fatal-infos`: **0 errors, 0 warnings** (22 info lints)
- `flutter test`: **176/176 passed** (including Whisper normalization, Hinglish commands, Quick Contacts direct-call flow, SpinWave music routing, TTS text sanitizer, and KWS regression guard)
- Python `sherpa-onnx 2.0.4` TTS empirical verification:
  - Confirmed `espeak-ng-data` (`dataDir`) returns `sr=0, n=0` on BOTH Piper & Kokoro in `sherpa-onnx 2.0.4`
  - Confirmed bundled `assets/tts/lexicon-en-us.txt` (SHA-256 base `8b67ae54...` + 20 verified NORYX custom words) synthesizes `"Hey Noryx, opening WhatsApp and calling Mummy."` cleanly: **Piper** `16 kHz / 51,968 samples (max 0.64)`, **Kokoro v0.19** `24 kHz / 65,283 samples (max 0.36)`
- `app-release.apk` (v7, full release with `NoryxAccessibilityService` + `CALL_PHONE` + `USE_FULL_SCREEN_INTENT` + `com.vibeflow.music_player` `<queries>`): `127,546,413` B (`arm64-v8a`) · `v2+v3` RSA-4096 verified · 16 KB `zipalign=0` · SHA-256 `5D44D67C90BE632D170AA94AF0AE009AA26F17C98F2EC561C32795412A109DD8`
- `app-diagnostic-no-accessibility.apk` (v7, ready for `adb install -r`): `128,093,073` B (`arm64-v8a`) · `v2+v3` RSA-4096 verified · 16 KB `zipalign=0` · SHA-256 `0B4EFAF2BA5D6449D3F379CE1BBF308D0DFE8F7C9C67339047667AEC95F9E760`
- **Physical device:** `e5faa267` (`realme RMX3853`) was **not connected** during v7 packaging; v5 (`d99bb8c`) was previously device-verified live (551 ms cold start, 0 crashes, live `ARMED` KWS). Install v7 via `adb install -r` once USB is reconnected.

## Completed in `ee48a1b` (v7)

1. **Real Offline Speech Output (`lib/core/services/noryx_tts_service.dart` + `assets/tts/lexicon-en-us.txt` + `MainActivity.kt`):**
   - Root-caused silent TTS: `sherpa-onnx 2.0.4` ignores `dataDir` / `espeak-ng-data`, and prior `catch (_) {}` hid all failures.
   - Bundled official `lexicon-en-us.txt` + 20 verified custom words (`whatsapp`, `gmail`, `noryx`, `instagram`, `hindi`, `marathi`, `hinglish`, `mummyji`, `papaji`, etc.).
   - Wired **Kokoro v0.19** (`OfflineTtsKokoroModelConfig`) AND **Piper/VITS** (`OfflineTtsVitsModelConfig`) with `USAGE_MEDIA` `AudioTrack` output.
   - Added strictly-offline Android `TextToSpeech` fallback (`!voice.isNetworkConnectionRequired` only — never cloud voices) for instant speech before downloading neural TTS or when speaking Devanagari text.
   - Added KWS echo suppression during playback + 700 ms cooldown.
   - Wired voice reply speaker toggle (ON by default) + Push-to-Talk Mic button directly into **Assistant (`ChatScreen`)** (works even without KWS pack installed).
2. **Natural Verbal Instruction Parsing (`lib/core/services/action_router.dart`):**
   - `normalizeSpokenCommand()` strips Whisper noise tags (`[BLANK_AUDIO]`, `(music)` while preserving phone area codes like `+91 (98765) 43210`), leading wake phrase (`"Hey NORYX,"`), polite fillers, trailing punctuation, and Hinglish patterns (`"Mummy ko call karo"`, `"WhatsApp kholo"`, `"Kesariya bajao"`).
   - Added `"turn on/off flashlight"` (`setTorch`) and common app synonyms.
   - Trims command audio gently (`energyTrim(rmsFloor: 0.008)` + 160 ms padding) before Whisper decoding.
3. **In-App Quick Contacts & Optional Direct Call (`saved_contacts` SQLite v3 + `lib/features/contacts/saved_contacts_screen.dart`):**
   - Added `saved_contacts` table (transactional v2→v3 migration, preserves all existing notes/reminders/memories).
   - `ActionRouter` checks user-saved Quick Contacts FIRST (zero `ContactsContract` scan when matched).
   - Added optional `CALL_PHONE` runtime permission + `placeDirectCall` (`Intent.ACTION_CALL`) after **one-step verbal `"Yes / No"` or tap confirmation** right on `WakeOverlayScreen` (and `ChatScreen`). Falls back to `ACTION_DIAL` if permission not granted or contact disables direct call.
   - Never dials unconfirmed, never exposes calling to LLM/background principals.
4. **SpinWave External Music Player Routing (`com.vibeflow.music_player` from `C:\music`):**
   - Added `com.vibeflow.music_player` to `<queries>` & launch allowlist (SpinWave code kept completely separate, NOT merged into NORYX).
   - Added `playMusic(query)` sending `MediaStore.INTENT_ACTION_MEDIA_PLAY_FROM_SEARCH` targeting `com.vibeflow.music_player`, with launch fallback if SpinWave lacks that intent filter.
   - **Honest gap:** Inspected `C:\music\android\app\src\main\AndroidManifest.xml` and `MainActivity.kt` — SpinWave currently only declares `MAIN/LAUNCHER` and does not yet handle `MEDIA_PLAY_FROM_SEARCH`. So NORYX opens SpinWave and sends the query intent, and SpinWave will need a small intent receiver added to auto-start a specific track.
5. **Gallery White Theme (`g2/luma_next`) + `384×384` Razor-Sharp Particle Entity:**
   - Adopted `luma_next`'s Warm Rice / Studio Paper palette (`#F6F4EF` canvas, `#FFFFFF` hairline cards, `#0A0A0C` ink, `#F5C842` / `#FFF3C4` solar gold accents, frosted floating pill dock).
   - Kept the obsidian dark canvas exclusively for the `NoryxHoloEntity` display frame and lock-screen `WakeOverlayScreen`.
   - Upgraded `NoryxHoloEntity` from `196×196` → **`384×384`** (`FilterQuality.medium`, tight `0.80/0.05` HDR splat) plus a native-resolution GPU `drawPoints` starlight dust pass so the molten-gold character renders sharply on high-DPI displays.

## Honest Remaining Gaps

- **v7 not yet installed/verified live on RMX3853** (USB disconnected at packaging time).
- **SpinWave auto-play:** Needs a `MEDIA_PLAY_FROM_SEARCH` intent receiver added inside `C:\music` (separate project, not modified here).
- **Hardware-DSP hotword:** Stock Android 16 / ColorOS still restricts always-off DSP hotword to privileged `ROLE_ASSISTANT` apps; NORYX uses a user-armed foreground KWS service.
- **No official Marathi Piper TTS** in `sherpa-onnx` yet (device offline voice handles Devanagari fallback if installed on the phone).
- **Dual SQLite DBs & Gmail OAuth:** `noryx_local.db` and `noryx_workspace.db` remain separate; Gmail OAuth awaits user's Google Cloud Android OAuth client ID.
