RESUME EXISTING PROJECT IN AGENTIC EXECUTION MODE.

This project was previously being developed in another conversation.

Do not restart the project or repeat completed work.

CURRENT CHECKPOINT:
- Canonical workspace: E:\noryx\NORYX_WORK\canonical
- Branch: integration/m0102-m017-completion
- Latest code commit: 0532eed (final build, live-verified on RMX3853)
- Delivery folder: E:\noryx\NORYX_FINAL\
- Latest artifacts (SHA-256 verified against checksums/SHA256SUMS.txt):
  - artifacts/app-release.apk (128,158,741 B, SHA-256 3928435905cc1321387c83fc23d23901812a4af72fdef2178c1cf74cae064a65) — full release with NoryxAccessibilityService
  - artifacts/app-diagnostic-no-accessibility.apk (128,158,596 B, SHA-256 977584dc2e15103787a103bb7484d5d1c971ace934df791f82ab50ae93cdd1e4) — currently installed on RMX3853
  - NORYX_MOBILE_FLUTTER_INTEGRATED_SOURCE.zip (2,102,751 B, SHA-256 77dda4f8eff11a026050ae813fa70aae345dd8ec4af6b9d6e3f68b15fc6958e6) — secret-free integrated source

VERIFIED STATUS:
- flutter analyze --no-fatal-infos: 0 errors, 0 warnings (20 info lints).
- flutter test: 180/180 passed.
- Live RMX3853 (e5faa267, app-diagnostic-no-accessibility.apk):
  - adb install -r -> Success (INSTALL_RC=0, user data & models preserved).
  - Cold start: TotalTime 368 ms (WaitTime 372 ms).
  - Assistant UI (final_chat.png): Kokoro Neural voice active, Qwen2.5 0.5B connected, "check my battery" -> "Your battery is at 56 percent."
  - Chunked MODE_STREAM AudioTrack (frameCount 4800, 24000 Hz): Turn 1 = 1.953 s (40,394 frames), Turn 2 warm Kokoro = 1.919 s (40,393 frames) — full clip + drain, zero cutoff.
  - Memory (warm Kokoro active): TOTAL PSS 494,756 kB (~495 MB), Graphics 12,176 kB (~12.2 MB).
- RAM-guarded warm LLM (0532eed): maxTokens default 128 (96 tokens / 1-2 short spoken sentences for voice), session GGUF hash cache, 90 s idle warm TTL, system RAM reserve max(1280 MiB, 20% RAM, memoryThresholdBytes) enforced before/during(8s)/after generation, immediate unload on memory pressure/thermal stop/background/idle.
- Warm 4-thread voice workers: Whisper 45 s idle unload, Kokoro/Piper TTS 60 s idle unload, WeSpeaker 60 s idle unload.

EXACT NEXT ACTIONS (ONLY IF USER REQUESTS FOLLOW-UP):
1. Do NOT create extra version bumps or rebuilds unnecessarily; keep changes minimal.
2. Time a live multi-turn Qwen2.5 0.5B voice/text prompt on RMX3853 to confirm warm-cache latency and PSS headroom under real generation.
3. If user wants AccessibilityService enabled on RMX3853, install artifacts/app-release.apk with explicit user approval on the phone verifier prompt.
4. If user approves editing C:\music (SpinWave), add a MEDIA_PLAY_FROM_SEARCH intent receiver there so specific tracks auto-start on arrival.
