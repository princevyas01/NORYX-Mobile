# NORYX Mobile — Authoritative Project State

**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Canonical Workspace:** `E:\noryx\NORYX_WORK\canonical`  
**Git Branch:** `integration/m0102-m017-completion`  
**Git Commit:** `d99bb8c`  
**Physical Device Verified:** `realme RMX3853` (`RE606FL1`, Android `16` / API `36`, `SM7675`, `arm64-v8a`, ~7.14 GiB RAM)  
**Updated:** 2026-12-22T09:24+05:30

## Verified Host, Build & On-Device Status

- `flutter analyze`: **0 errors, 0 warnings** (21 pre-existing info lints)
- `flutter test` (v4 full suite): **170/171** + standalone rerun **11/11** (`171/171` total pass prior to v5 KWS fix); v5 targeted regression suite (`holo_and_voice_test`, `kws_model_pack_test`, `model_store_recovery_test`): **30/30 passed**
- Python `sherpa-onnx 2.0.4` empirical check: `-mobile` encoder (`7d5a25fb...`) reproduced exact `Reshape_1` crash; standard archive (`f170013b...`) with all 12 `HEY NORYX` variants (`score=1.2, threshold=0.22`) **passed cleanly** and detected `LIGHT UP` on `test_wavs/0.wav`
- `app-release.apk` (v5 full release with `NoryxAccessibilityService` + `USE_FULL_SCREEN_INTENT`): `126,270,591` B (`arm64-v8a`) · `v2+v3` RSA-4096 verified · 16 KB `zipalign` OK · SHA-256 `CDFAB9F14A551FB46B596DCC1710D1CEA28A5AF85A7834DC22578BFEBEB7DD72`
- `app-diagnostic-no-accessibility.apk` (v5, **INSTALLED on `e5faa267`**): `126,818,013` B (`arm64-v8a`) · `v2+v3` RSA-4096 verified · 16 KB `zipalign` OK · SHA-256 `46F5F9CDD956AF2F7B176A0969EE384BB365D6F430F8049B9772963F688FEF14`
- **Live install & launch verified on `e5faa267`:** `adb install -r` → `Success`; cold start **`551 ms`**; **0 crashes/ANRs**; exact golden `j2.0` entity rendered on Home & full-screen obsidian `WakeOverlayScreen`; legacy `-mobile` pack safely blocked; **live `ARMED` state observed** (`N` ongoing notification + `"Armed · say \"Hey NORYX\""` in `v5_overlay.png`).

## Implemented & Verified in `d99bb8c`

1. **Exact `j2.0` golden particle entity (`lib/features/holo/`):** deterministic 8-layer geometry (seed `20261214`), HDR molten-gold pixel splat, obsidian pupil aperture, GPU `BlendMode.plus` orbits/spokes/filaments, 3D latitude scan ring, and obsidian `WakeOverlayScreen`.
2. **Lock-screen wake path:** `USE_FULL_SCREEN_INTENT`, `IMPORTANCE_HIGH` wake notification, dynamic `setShowWhenLocked(true)` / `setTurnScreenOn(true)` / `FLAG_KEEP_SCREEN_ON`, `EventChannel("com.noryx.mobile/wake_events")`, and ColorOS settings shortcuts (`Lock-screen wake access`, `Keep awake in battery`, `Default assistant settings`).
3. **M011 owner voice enrollment & verification:** `NoryxSpeakerBridge.kt` `saveProfile`/`loadProfiles` (`AndroidKeyStore` AES-256-GCM, zero raw audio saved, `mayAuthorizeAction` always `false`) + `OwnerVoiceService` (`sherpa_onnx.SpeakerEmbeddingExtractor` in `Isolate.run`, `j2.0` `energyTrim`, 5-sample enrollment, L2 centroid, cosine match) + interactive `SecurityScreen` card.
4. **End-to-end voice turn orchestrator (`NoryxVoiceAssistantService`):** `STOPPED → ARMED (Hey NORYX KWS, stopOnWake: false) → WAKE_DETECTED (overlay) → CAPTURING_COMMAND → VERIFYING_OWNER → RECOGNISING_SPEECH (Whisper int8) → EXECUTING (safe router / local Qwen2.5 LLM, calls remain confirmed!) → SPEAKING (Piper/VITS offline TTS via AudioTrack) → ARMED`.
5. **Fixed KWS `SIGABRT` crash:** Replaced crashing `-mobile` KWS archive with standard dynamic-shape `sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01.tar.bz2` (all 3 `.int8.onnx` files + 12 verified `HEY NORYX` variants) and added `KwsModelPack.incompatibleEncoderSha256` rejection guard.
6. **Cleaned stale `SecurityScreen` copy:** Updated outdated lines regarding `BiometricPrompt`, `Owner voice verification` status, and Dart `sherpa_onnx` speaker runtime.

## Honest Remaining Gaps

1. **Real audio end-to-end locked-screen voice test on RMX3853:** KWS arming is verified live; full owner enrollment + Whisper ASR + Piper TTS turn awaits downloading those models & recording 5 owner samples on the phone.
2. **TTS & VAD runtime gaps:** Piper/VITS (`espeak-ng-data`) is wired; **Kokoro** multi-speaker (`OfflineTtsKokoroModelConfig`) is not wired yet. **Silero VAD** is downloadable/verified while utterance trimming currently uses `j2.0`'s RMS `energyTrim`. No official Marathi Piper TTS exists in `sherpa-onnx`.
3. **Hardware-DSP hotword limitation:** Stock Android 16 / ColorOS reserves always-off hardware DSP wake (`SoundTrigger` / `AlwaysOnHotwordDetector`) for privileged `ROLE_ASSISTANT` system apps; NORYX uses a visible foreground KWS service instead.
4. **Full `app-release.apk` install:** Requires tapping **Allow** on ColorOS `InstallGuideActivity` (Play Protect already returned `VERIFICATION_ALLOW`).
5. **Dual SQLite DBs & Gmail OAuth:** `noryx_local.db` and `noryx_workspace.db` remain separate; Gmail OAuth requires user's Google Cloud Android OAuth client ID.
