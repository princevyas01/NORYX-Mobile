# NORYX Mobile — Privacy Review (M017)

**Package:** `com.noryx.mobile`  
**Date:** 2026-12-21  
**Core Principle:** LOCAL FIRST · PRIVACY FIRST · USER CONTROLLED

## 1. Data Inventory & Storage

| Data Category | Storage Location | Encryption / Protection | Leaves Device? |
|---|---|---|---|
| Notes, Reminders, Local Memories | App-private SQLite (`noryx_local.db` v2 & `noryx_workspace.db`) | App sandbox, `allowBackup="false"` | Never |
| SAF Document Metadata & Extracted Text | App-private SQLite + transient memory buffers | Persistable user-granted SAF URI only; buffers zeroed after extraction | Never (unless explicitly approved per Gemini task) |
| Owner Speaker Embeddings (M011) | App-private `files/speaker_profiles/` | Per-profile Android Keystore AES-256-GCM + AAD; deleting profile deletes its key | Never |
| Raw Microphone Audio (M012) | In-memory PCM16 ring buffers only | Never persisted to disk or logged | Never |
| Gemini API Key (M015) | `AndroidSecretVault` (`files/secret_vault/`) & `flutter_secure_storage` | Android Keystore AES-256-GCM + AAD | Sent only to `generativelanguage.googleapis.com` in `x-goog-api-key` header on explicitly approved requests |
| Gmail OAuth Access Tokens (M015) | Process memory only (Google Identity `AuthorizationClient`) | Never written to DB/SharedPreferences/logs; never crossed into Dart | Only to Google Gmail API |
| Audit / Runtime Journal | App-private rotated bounded JSONL | Stores event category/result only — never raw query, phone number, message body, document content, or API keys | Never |
| Local AI Model Weights (M013) | App-private `local_models/` | Imported via user SAF selection with SHA-256 verification | Never |

## 2. Consent Controls

- **Cloud AI (Gemini):** Disabled by default. Turning it on enables only the settings gate; every request requires a fresh consent dialog displaying the exact UTF-8 payload, reason, model, and size. Single-use receipt consumed before dispatch.
- **Gmail:** Separate OAuth flow (`gmail.readonly` for read/search, `gmail.compose` for drafts/M016 send). Disconnecting calls Google `revokeAccess()`.
- **Permissions:** Requested strictly in context (`contacts` when searching contacts, `torch` when toggling flashlight, `microphone` when arming diagnostic). Denied permissions degrade gracefully without crashing.
- **Telemetry:** Zero analytics, zero crash reporting, zero remote configuration, zero third-party ad/tracking SDKs.

## 3. User Deletion Controls

- Delete individual notes, reminders, memories, or clear all memories (`NoryxMemoryScreen`).
- Delete individual or all speaker profiles + their Keystore keys (`SecurityScreen` / `NoryxSpeakerBridge.deleteAllProfiles`).
- Delete Gemini API key and disable cloud immediately (`SettingsScreen` / `NoryxGeminiSettingsScreen`).
- Disconnect and revoke Gmail OAuth access (`NoryxGmailAccessScreen`).
- Release SAF document grants and remove imported models (when idle).
