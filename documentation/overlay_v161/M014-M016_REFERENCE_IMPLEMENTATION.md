# M014-M016 executable reference modules

**Evidence date:** 2026-12-20  
**Application integration:** NONE. The original Flutter project remains unavailable and M010.2 is still open. These modules are implementation references and testable contracts, not completed NORYX app milestones.

## M014: Local data schema reference

Files: `reference/m014/sql/`, `reference/m014/README.md`, `tests/test_m014_local_schema.py`.

The additive SQL prototype defines namespaced tables for notes, reminders, and SAF persisted-grant metadata. It supplies note content/deletion revisions, optional FTS5 with backfill and triggers, reminder schedule revisions, invalidation of stale notification IDs, and URI-only document capability records. Nineteen SQLite tests currently exercise schema constraints, idempotence, FTS synchronization/backfill, note revisioning, reminder callback invalidation, and SAF grant constraints.

Before migration, inspect the genuine existing database schema/version and implement a transaction under the database component already used by the app. Do not blindly execute the reference script. It does not define the real application's database version, encryption, backup/restore or data-retention policy. Host SQLite 3.46.1 is not the handset SQLite.

FTS5 is optional. If the Realme's SQLite lacks FTS5, notes still need an indexed, bounded fallback search. SAF access must be through picker-returned `content://` URIs and actual persistable permission flags, not broad storage permissions. Android's SAF documentation describes user-selected documents and persistable URI grants; moved/deleted documents can still become unavailable. See <https://developer.android.com/training/data-storage/shared/documents-files>.

Reminder schema state does not schedule alarms. Android 14 denies `SCHEDULE_EXACT_ALARM` to most newly installed apps targeting Android 13+ unless an exemption applies. Check `canScheduleExactAlarms()`, request special access only where justified, and provide an inexact fallback/clear limitation when denied. `USE_EXACT_ALARM` is policy-limited and must not be added unless the app qualifies. See <https://developer.android.com/about/versions/14/changes/schedule-exact-alarms> and <https://developer.android.com/develop/background-work/services/alarms>.

## M015: Per-task Gemini consent reference

Files: `reference/m015/`, `reference/m015/README.md`.

The Kotlin/JVM gate requires cloud enabled, visible foreground UI, user initiation and either local insufficiency or an explicit Gemini request. The prompt binds the task type, model ID, reason, disclosure text, enumerated data classes, personal-data flag and exact serialized payload SHA-256. Approval is per task, one-use, short-lived, process-local, payload-bound and invalidated on decline, process teardown, cloud disable, background transition, expiry or payload mismatch. Concurrent consumption is serialized. It has no HTTP client and stores no API key.

The adapter must construct the disclosure and preview from the exact request payload, show what content/data classes leave the device, then pass the same final serialized bytes to `consume()` immediately before transport. On success it must require both `AUTHORIZED_ONCE` and a non-null `authorizedPayload`, then stream only that frozen payload to HTTP. It must not reuse the caller-owned mutable array after the decision. The returned wrapper expires with the original receipt and permits only one transport claim; delayed use or retry requires a fresh consent flow. The digest prefix is not a substitute for a readable disclosure. Gmail access remains a separate OAuth integration. This reference does not implement Gmail, secure key storage, a network allowlist or API compatibility tests.

## M016: Allowlisted action authorization reference

Files: `reference/m016/`, `reference/m016/README.md`.

The Kotlin/JVM policy issues one-use permits bound to exact canonical action bytes. Low-risk allowlisted actions may proceed with a short-lived permit. Consequential actions require explicit visible-UI confirmation. Delete/security operations additionally require an adapter-supplied, fresh, action-bound auth-per-use Keystore proof. Calls default to Android `ACTION_DIAL`; direct calls are disabled by default and require explicit opt-in, `CALL_PHONE` and confirmation. Payment execution is denied by this reference. Messages and emails require explicit confirmation and a preview derived from the same canonical structure as the payload digest.

On successful consumption, the adapter receives `AuthorizedActionPayload`; it must dispatch the action exclusively from those frozen canonical bytes, not the caller's mutable array. The wrapper expires with the original permit and permits only one execution claim; delayed use or retry requires fresh authorization. The policy snapshots the request and successful transport payload. The reference cannot independently validate Android Intents, contact disambiguation, runtime permissions, accessibility nodes, app/package capability or the cryptographic validity of a Keystore signature. Its boolean signature-verification field is only an adapter contract; the Android adapter must verify the auth-per-use signature after BiometricPrompt before supplying proof. Android's BiometricPrompt documentation describes auth-per-use Keystore keys for high-value operations: <https://developer.android.com/identity/sign-in/biometric-auth>.

## Combined host verification

Run from the kit root:

```bash
reference/run-policy-tests.sh
```

The aggregate script is `reference/run-policy-tests.sh`; it runs 163 Python tests then compiles all four Kotlin reference suites in one compiler pass (136 cases / 414 assertions). All results are host tests only. None establishes Flutter integration, Android SDK compilation, native service execution, actual Gemini calls, actual biometric auth, reminder delivery or physical-device behavior.

## Milestone evidence boundary

| Milestone | Detached work now present | Still required for actual app completion |
|---|---|---|
| M014 | SQLite schema + FTS5 option + 19 SQLite tests | Inspect original DB, safe migration, Flutter repo, SAF integration, AlarmManager/notifications, device tests |
| M015 | Per-task Gemini consent gate + frozen one-use payload + 30 Kotlin tests / 104 assertions | Consent UI, API-key storage, network transport, no-request instrumentation, Gemini compatibility, separate Gmail OAuth |
| M016 | Exact-action allowlist/confirmation gate + frozen one-use canonical payload + 35 Kotlin tests / 91 assertions | Real tool schema/router, preview rendering, native capability checks, BiometricPrompt/Keystore, Android actions and end-to-end tests |

M017 remains impossible to release until these modules are integrated into the genuine application and M010.2 through M016 acceptance is satisfied.

## Current Android API cross-check (2026-12-20)

- Exact alarms: check `AlarmManager.canScheduleExactAlarms()` before invoking exact scheduling APIs. Android 14+ denies `SCHEDULE_EXACT_ALARM` by default for most newly installed apps targeting API 33+, with exemptions/pre-grants; `USE_EXACT_ALARM` is policy-limited. Provide an inexact fallback where the user's intent permits it. Source: https://developer.android.com/about/versions/14/changes/schedule-exact-alarms.
- Storage Access Framework: persist only flags returned by the picker, use `takePersistableUriPermission()`, verify persisted grants through `getPersistedUriPermissions()`, and handle moved/deleted documents by asking the user to select them again. Source: https://developer.android.com/training/data-storage/shared/documents-files and https://developer.android.com/reference/android/content/ContentResolver.
- Sensitive actions: Android documents auth-per-use Keystore keys with `BiometricPrompt`. The native adapter must verify the signed action challenge before creating a trusted proof; the reference policy cannot provide that cryptographic boundary. Source: https://developer.android.com/identity/sign-in/biometric-auth.

M014 follow-up integrity: persisted document read/write/revocation changes now advance the URI-grant revision automatically. M014 has 19 host SQLite tests. M015 additionally discloses/bounds payload size, verifies declared length at consumption, and returns a frozen one-use transport payload; it now has 30 cases / 104 assertions. M016 returns an analogous frozen canonical action payload after final permit validation; it now has 35 cases / 91 assertions.
