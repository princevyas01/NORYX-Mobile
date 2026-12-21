# NORYX M012-M017: Dependency-Ordered Engineering Backlog

**Purpose:** Preserve exact implementation order and acceptance boundaries for the authentic Flutter project. Detached policy/schema modules now exist for M012-M016, but none is integrated into the application. This backlog does not claim M012-M017 app milestones complete.

## Dependency graph

`M010.2 -> M011 -> M012 -> M013 -> M014 -> M015 -> M016 -> M017`

Some modules can be developed in parallel after their interfaces are defined, but release acceptance remains sequential. Any change to the real app must preserve the known-good M010.2 build/device checkpoint.

## M011: Speaker-score research and optional personalization integration

Depends on M010.2. Integrate no model until the consented, speaker-disjoint Hindi/Marathi/English/Hinglish study and physical-device benchmark are available. Speaker similarity is never authentication or authorization. Retention, deletion, encryption and model provenance are part of acceptance. Use the detached evaluator only as a data-analysis tool; do not copy it into production runtime.

## M012: Wake word, audio capture, ASR and neural TTS

Depends on M010.2 native baseline and M011 security boundary. Implement the lifecycle defined in `M012_ANDROID_MICROPHONE_LIFECYCLE.md`. Use a single native audio owner. KWS only while armed; start ASR only after a wake event. TTS is offline and must not use a network-connected platform voice. Validate English and Indic pronunciation separately. No microphone auto-start after reboot.

Acceptance: physical Realme state transitions, no capture when stopped, no hidden background start, KWS false-accept/false-reject data, ASR error rates on consented language cohorts, TTS intelligibility/naturalness review, model lifecycle teardown, thermal/battery measurements.

## M013: Local intelligence and resource governor

Depends on actual Realme hardware discovery and M012 audio lifecycle. Freeze model artifact IDs, quantization, licenses, SHA-256, runtime version and supported ABI. Import via Storage Access Framework; no silent model downloads. Implement one model registry and one model lifecycle coordinator, not duplicate model copies. Use memory headroom, low-memory callbacks, thermal status and foreground task importance to admit/deny loads. OOM or native runtime failure must unload cleanly and leave deterministic commands operational.

Acceptance: measured cold/warm latency, peak native+managed memory, load/unload cycles, no duplicate runtime handles, memory pressure behavior, airplane-mode inference, exact hashes and license attributions. Device model size selection is forbidden before hardware evidence.

## M014: Notes, reminders, documents and durable local data

Detached reference status: `reference/m014/sql/` contains an additive notes/reminders/SAF schema and optional FTS5 trigger script, with 19 host SQLite tests. This is not a migration for the absent app database.

Depends on verified storage/database baseline and permission center. Keep notes and reminders available without an LLM. Use SQLite migrations with transaction tests and backup/restore behavior. Use Storage Access Framework document URIs, not broad storage permission. Reminder scheduling must account for Android exact-alarm policy, reboot, timezone changes, Doze and permission denial.

Acceptance: migration from the original DB, query/search correctness, recurrence/timezone edge cases, notification permission denial, exact-alarm fallback behavior, document URI revocation and offline operation.

## M015: Optional Gemini and authorized email integration

Detached reference status: `reference/m015/` contains a one-task/one-payload consent gate (30 cases / 104 assertions). It does not make network calls, hold the API key or implement Gmail.

Depends on a stable local router, settings store and security UI. Gemini is never a silent fallback. Each cloud request requires fresh consent that previews task purpose, exact data classes to be sent, model, and whether personal data is involved. Disable means no API request code path can execute. API key is encrypted and never logged. Gmail access is a separate OAuth/API integration with minimum scopes; Gemini does not itself grant inbox access. Sending email requires a separate explicit final confirmation.

Acceptance: network instrumentation proves zero request when disabled or declined; approved request sends only the previewed payload; API-key redaction; OAuth scope review; token revocation; expired/invalid credential handling; airplane-mode local behavior.

## M016: Allowlisted Android action router and routines

Detached reference status: `reference/m016/` contains exact-action one-use permits, confirmation and auth-per-use proof contract (35 cases / 91 assertions). It does not execute Android actions or invoke/verify BiometricPrompt.

Depends on M012 command parsing, M014 local data, and M015 optional connector boundaries. The LLM proposes typed intents; it never receives unrestricted device APIs. Every action is validated against a closed schema, per-tool permission, current Android capability state and risk class. Calls, message/email sends, deletion, payments, account/security changes require explicit action confirmation and appropriate device authentication. Ambiguous contact names must return a disambiguation request, not guess. Routines may not bypass confirmation policy.

Acceptance: unit tests for every command route, invalid argument fuzzing, unknown-tool rejection, duplicate action suppression, cancellation semantics, confirmation freshness, action audit privacy and accessibility service limitations.

## M017: Release engineering

Depends on M010.2 through M016 acceptance. Generate reproducible debug and release builds with the preserved dependency lockfile and signing continuity. Run static analysis, all unit/widget/integration tests, APK inspection, ABI/minSdk compatibility, signature verification, fresh install and in-place update test. Verify no secrets/model-to-license violations in package. Produce source ZIP, release APK, checksums, SBOM/dependency license report, device test evidence, privacy/security guide and recovery checkpoint.

Release is not complete until the physical Realme device launches the exact package, critical workflows pass, and no open P0/P1 defect remains.

## Hard rule

Do not implement M011-M017 against a fabricated scaffold. The authoritative source is the original `com.noryx.mobile` Flutter project. If source cannot be recovered, report the specific file/source blocker and continue only with independent research/test tooling that cannot damage or misrepresent the app.
