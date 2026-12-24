# NORYX Instant Offline Voice Commands & Scripts

Every command below executes deterministically on-device in milliseconds (`ActionRouter`) **without needing the local LLM** and **with the Gemini API key completely shut down**.

## Continuous Listening & Gemini Privacy Lock
- **Continuous listening:** `Arm Hey NORYX` stays armed continuously (`stopOnWake: false`) and automatically resumes listening after every spoken reply until you tap **Stop Hey NORYX**.
- **Hard Gemini privacy shutdown:** While continuous wake-word listening, voice capture, call confirmation, or any app/device script is active, `GeminiService` refuses to even read the stored API key or send any request. Gemini is **only** usable when wake listening is stopped, you explicitly tap **Ask Gemini**, and you approve the per-request text consent dialog.

## Any-App Launcher (Fuzzy Match — Zero LLM)
- Say `"open <any app name>"`, `"launch <any app>"`, `"<app> kholo"`, `"<app> open kar"`, or scrambled phrases like `"hey yaar instagram zara khol do na"`.
- Works for **any installed launcher app** (WhatsApp / `"wa"`, YouTube / `"yt"`, Instagram, Telegram, Spotify, Calculator, Camera, Chrome, Gmail, Maps, Photos, Messages, Dialer, SpinWave, Settings, etc.) with typo-tolerant fuzzy matching.

## Daily Routines & Device Status
- **Morning briefing / Status report:** `"morning briefing"`, `"brief me"`, `"daily summary"`, `"status report"`, `"phone status"`, `"device info"`
- **Battery:** `"battery"`, `"check my battery"`, `"how much battery"`, `"battery percentage"`, `"kitni battery bachi hai"`
- **RAM / Memory:** `"check my ram"`, `"free ram"`, `"how much ram"`, `"ram kitna khali hai"`
- **Storage:** `"check my storage"`, `"how much space is left"`, `"space left"`, `"kitni jagah bachi hai"`
- **Clock & Date:** `"what time is it"`, `"time kya hua"`, `"abhi kitne baje hai"`, `"what day is today"`, `"aaj kaun sa din hai"`
- **Sleep mode:** `"good night"`, `"sleep mode"`, `"night mode"` (flashlight off + standby)

## Music, Flashlight, Settings, Notes & Calling
- **SpinWave music handoff:** `"play <song>"`, `"play <song> on SpinWave"`, `"gaana baja <song>"`, `"<song> bajao"`
- **Flashlight:** `"turn on flashlight"` / `"torch jalao"` / `"light jalao"`, `"turn off flashlight"` / `"flashlight band karo"`
- **Settings:** `"open wifi"`, `"open bluetooth"`, `"open notifications"`, `"open app permissions"`, `"open accessibility settings"`
- **Notes:** `"create a note about ..."`, `"note likh lo ..."`, `"remember that ..."`, `"find my notes for ..."`
- **Screen reading:** `"read the screen"` / `"screen padh"` (requires Accessibility build + explicit user enablement)
- **Calling (Quick Contacts first):** `"call <name>"`, `"<name> ko call karo"`, `"mummy la zara call kar"` — always requires explicit `"Yes"` / `"No"` or tap confirmation.

## Flexible Word Order + Open-Ended Reasoning
- Scrambled English, Hinglish, and Marathi sentences are rewritten automatically in `<1 ms` (`ActionRouter._rewriteFlexibleIntent`).
- For open-ended questions outside scripts, NORYX uses your local GGUF model (`Qwen2.5 0.5B` fastest, or `Qwen2.5 1.5B` with a **151,936-token** multilingual vocabulary). The local LLM never launches apps, places calls, or sends messages on its own.
