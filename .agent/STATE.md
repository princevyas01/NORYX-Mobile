# NORYX Mobile — Authoritative Project State

**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Canonical Workspace:** `E:\noryx\NORYX_WORK\canonical`  
**Git Branch:** `integration/m0102-m017-completion`  
**Code Commit:** `0532eed`  
**Updated:** 2026-12-22T22:08+05:30

## Verified Host, Build & Artifact Status (`0532eed`)

- `flutter analyze --no-fatal-infos`: **0 errors, 0 warnings** (20 info lints).
- `flutter test`: **180/180 passed** (includes `v8_runtime_fixes_test.dart`, `v8_ui_smoke_test.dart`, `action_router_security_test.dart`, `local_runtime_test.dart`).
- `E:\noryx\NORYX_FINAL\artifacts\app-release.apk` (with `NoryxAccessibilityService`): `128,158,741` B (`arm64-v8a`) · `v2+v3` signed · 16 KB `zipalign` OK · SHA-256 `3928435905cc1321387c83fc23d23901812a4af72fdef2178c1cf74cae064a65`
- `E:\noryx\NORYX_FINAL\artifacts\app-diagnostic-no-accessibility.apk` (no `AccessibilityService`, **installed live** on RMX3853): `128,158,596` B (`arm64-v8a`) · `v2+v3` signed · 16 KB `zipalign` OK · SHA-256 `977584dc2e15103787a103bb7484d5d1c971ace934df791f82ab50ae93cdd1e4`
- `E:\noryx\NORYX_FINAL\NORYX_MOBILE_FLUTTER_INTEGRATED_SOURCE.zip` (secret-free): `2,102,751` B · SHA-256 `77dda4f8eff11a026050ae813fa70aae345dd8ec4af6b9d6e3f68b15fc6958e6`
- Checksum manifest: `E:\noryx\NORYX_FINAL\checksums\SHA256SUMS.txt`

## Live RMX3853 Verification (`0532eed`, `app-diagnostic-no-accessibility.apk`)

- **Install:** `adb install -r` → `Success` (`INSTALL_RC=0`, preserved all app data and installed models).
- **Cold start:** `TotalTime: 368 ms` (`WaitTime: 372 ms`), zero `FATAL` / `SIGABRT`.
- **UI & Models (`final_chat.png`):** Assistant screen shows white theme, `Voice: Kokoro Neural · Local first`, and `Local LLM connected: qwen2.5-0.5b-instruct-q4_k...`; `"check my battery"` returned `"Your battery is at 56 percent."`.
- **Full-length Kokoro neural TTS playback (`AudioTrack` `MODE_STREAM` chunked fix, `task-1647`):**
  - `frameCount`: `4800` frames (`200 ms` ring buffer at `24000 Hz`, `chunkSize=2048`).
  - Turn 1 (`AudioTrack 2180`): `22:05:36.916` → `22:05:38.869` = **`1.953 s`** (`40,394` frames delivered = `1.683 s` audio + `270 ms` drain, no cutoff).
  - Turn 2 (`AudioTrack 2181`, warm Kokoro): `22:05:46.737` → `22:05:48.656` = **`1.919 s`** (`40,393` frames delivered = `1.683 s` audio + `236 ms` drain, no cutoff).
- **Memory (`dumpsys meminfo`, warm Kokoro active):** `TOTAL PSS: 494,756 kB` (`~495 MB` / `483 MiB`), `Graphics: 12,176 kB` (`~12.2 MB`).

## Key Implemented Fixes (`e4d5c84` + `0532eed`)

1. **Model Manager & corrupt storage recovery:** Per-key `bad base-64` recovery in `LocalRuntimePreferences` (deletes only unreadable key, sets warning banner), fail-closed reads in `SecureStore`, immediate default config render in `ModelsScreen`, `Isolate.run` SHA-256 verification, and `Expanded` fix on `LOCAL INFERENCE POLICY` header.
2. **Smooth 60 FPS GPU UI:** Pure GPU `CustomPainter` `NoryxHoloEntity` with cached shaders and preallocated `Float32List` buffers; automatic `Ticker` pause when inactive, covered by another route, in an inactive tab (`TickerMode`), or backgrounded; duplicate `WakeOverlayScreen` push removed; `SecurityScreen` Future cached.
3. **Full-length natural offline speech & warm voice workers:** Chunked `MODE_STREAM` `AudioTrack` (`200 ms` ring buffer, `2048`-sample chunks, drain delay) in `NoryxOfflineVoiceRuntime.kt`; packed PCM16 `playPcm16` IPC; warm 4-thread isolates with idle auto-unload (`Whisper`: `45 s`, `Kokoro/Piper TTS`: `60 s`, `WeSpeaker`: `60 s`); debug-tag speech sanitizer; voice-capture error/retry handling; natural spoken replies in `ActionRouter` + Hinglish torch phrases.
4. **RAM-guarded warm Qwen2.5 LLM (`local_llm_service.dart`, `local_runtime_preferences.dart`, `local_runtime_policy.dart`):**
   - Default `maxTokens` reduced to **`128`** (voice turns clamped to `96` tokens with 1–2 short spoken sentences prompt).
   - Session GGUF SHA-256 cache (`_verifiedFiles` keyed by path + size + mtimeMs) avoids re-hashing unchanged files during a session.
   - Keeps Qwen2.5 warm for up to **`90 s`** between consecutive turns so follow-ups avoid reloading from flash storage.
   - Enforces system RAM reserve `max(1280 MiB, 20% total RAM, memoryThresholdBytes)` (~`1.43 GiB` on `7.14 GiB` RMX3853) at admission, preflight before each warm turn, every `8 s` during generation, and post-generation.
   - Immediately unloads on idle timeout, memory pressure (`didHaveMemoryPressure`), thermal/RAM guard stop, error/truncation, or when NORYX leaves the foreground (`paused`/`hidden`/`detached`).

## Honest Remaining Gaps

- **Installed variant:** `app-diagnostic-no-accessibility.apk` is the currently installed APK on RMX3853 (full `app-release.apk` with `NoryxAccessibilityService` is built and signed in `E:\noryx\NORYX_FINAL\artifacts\`, awaiting explicit user install approval if Play Protect / ColorOS `InstallGuideActivity` prompts).
- **Live multi-turn Qwen2.5 timing:** `128`-token default, `96`-token concise voice prompt, session hash cache, and `90 s` RAM-guarded warm cache are implemented, unit-tested (`180/180`), and built/installed, but `task-1647` exercised two deterministic `"check my battery"` + Kokoro TTS turns rather than timing a live multi-turn Qwen2.5 prompt on-device.
- **SpinWave auto-play:** `C:\music` (`com.vibeflow.music_player`) needs a `MEDIA_PLAY_FROM_SEARCH` intent receiver added inside that separate repo (untouched here).
- **Hardware-DSP hotword:** Stock Android 16 / ColorOS restricts always-off DSP hotword to privileged `ROLE_ASSISTANT` apps; NORYX uses a visible user-armed foreground KWS listener.
- **Marathi neural TTS & Gmail OAuth:** No official Marathi Piper voice in `sherpa-onnx` yet; Gmail OAuth still awaits the user's Google Cloud Android OAuth client ID.
- **Dual SQLite DBs:** `noryx_local.db` and `noryx_workspace.db` remain separate.
