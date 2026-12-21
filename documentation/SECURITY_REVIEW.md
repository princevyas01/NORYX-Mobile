# NORYX Mobile — Security Review (M017)

**Package:** `com.noryx.mobile`  
**Branch:** `integration/m0102-m017-completion`  
**Date:** 2026-12-21  
**Build Scope:** Host-verified build & static/unit audit (physical Realme verification pending device connection)

## 1. Non-Negotiable Security Boundaries Verified in Source

| Boundary | Enforcement Mechanism | Status |
|---|---|---|
| **Local-first / no silent cloud fallback** | `GeminiService` (Dart) and `NoryxGeminiBridge` / `GeminiConsentGate` (Kotlin) block every network call unless cloud is explicitly enabled AND a fresh single-use consent receipt matches the exact UTF-8 payload SHA-256. | Source + Unit Tests PASS |
| **No hardcoded API keys / secrets** | `AndroidSecretVault` encrypts user-supplied keys via non-exportable Android Keystore AES-256-GCM with AAD. Dart `SecureStore` uses `flutter_secure_storage` (Keystore-backed). Zero secrets found in repo. | Source Audited |
| **BYO Gemini API key risk disclosure** | Documented in UI and docs: mobile client-app BYO API keys cannot be made completely unextractable from a compromised device; never embed a shared developer key. | Disclosed |
| **Speaker matching != authentication** | `SpeakerProfileService.MatchResult.mayAuthorizeAction` returns `false`. `NoryxSpeakerStatus.fromMap` hardcodes `mayAuthorizeAction: false` even if native returned `true`. Unit-tested. | Source + Unit Tests PASS |
| **Biometric auth-per-use (M016)** | `BiometricPerUseSigner` uses AndroidX `BiometricPrompt` + `BIOMETRIC_STRONG` + Android Keystore ECDSA (`secp256r1`, `SHA256withECDSA`) with `setUserAuthenticationRequired(true)` and `setInvalidatedByBiometricEnrollment(true)`. `MainActivity` extends `FlutterFragmentActivity`. | Compiled (Device test pending) |
| **No silent calls / SMS** | `AndroidActionRouter` uses `ACTION_DIAL` and `ACTION_SENDTO` (`smsto:`/`mailto:`) system composers. `CALL_PHONE` and `SEND_SMS` are **NOT** requested in `AndroidManifest.xml`. | Verified in Manifest + Tests |
| **Gmail OAuth least-privilege (M015)** | Uses Google Identity `AuthorizationClient` (`play-services-auth:22.0.0`), never legacy Google Sign-In. Requests `gmail.readonly` only for read/search and `gmail.compose` only for draft/send. **No access token crosses into Dart.** No `sendEmail` method on `NoryxGmailBridge`. | Source + 243 Contract Tests |
| **Gmail non-atomic verify-then-send & uncertain outcome** | Disclosed: Gmail REST lacks atomic compare-and-send; a concurrent draft edit could race between re-fetch and dispatch. Network error/5xx raises `GmailSendOutcomeUnknownException` — UI warns user to check Gmail Sent and never auto-retries. | Disclosed + Handled |
| **Runtime permission allowlist (M016)** | `NoryxActionBridge.requestActionPermission` accepts **only** `contacts` (`READ_CONTACTS`) and `torch` (`CAMERA`). Arbitrary strings are rejected both in Dart and Kotlin. Max 2 system dialogs before routing to Settings. | Source + Unit Tests PASS |
| **Microphone foreground service (M012)** | `VoiceCaptureService` and `NoryxVoiceForegroundService` are `exported="false"`, `foregroundServiceType="microphone"`, non-sticky (`START_NOT_STICKY`), no boot-time microphone start, visible notification with Stop action. | Verified in Manifest + Source |
| **Local LLM & GGUF integrity (M013)** | `LocalModelStore` imports only user-selected SAF URIs into app-private storage, verifies SHA-256, validates GGUF v2/v3 headers (`GgufHeaderValidator`), and guards deletion against active leases (`ModelLeaseRegistry`). No automatic remote downloads. | Compiled (Device benchmark pending) |
| **Storage Access Framework only (M014)** | No `MANAGE_EXTERNAL_STORAGE`, no `READ_EXTERNAL_STORAGE` / `WRITE_EXTERNAL_STORAGE`. Documents accessed strictly via SAF persistable URIs. | Verified in Manifest |
| **No telemetry / analytics / hidden backends** | Zero analytics, crash-reporting, remote-config, or ad SDKs in `pubspec.yaml` or `build.gradle.kts`. `android:allowBackup="false"`, `android:usesCleartextTraffic="false"`. | Verified |

## 2. Manifest Exported Components Audit

- `.MainActivity` (`exported="true"` — required launcher activity, `FlutterFragmentActivity`)
- `.NoryxAccessibilityService` (`exported="true"`, guarded by `android.permission.BIND_ACCESSIBILITY_SERVICE`)
- `.NoryxReminderBootReceiver` (`exported="true"`, guarded by `android.permission.RECEIVE_BOOT_COMPLETED`, `BOOT_COMPLETED` only)
- `.VoiceCaptureService` (`exported="false"`, `foregroundServiceType="microphone"`)
- `com.noryx.mobile.voice.NoryxVoiceForegroundService` (`exported="false"`, `foregroundServiceType="microphone"`)
- `.NoryxReminderReceiver` (`exported="false"`)
- `com.noryx.mobile.reminders.ReminderAlarmReceiver` (`exported="false"`)
- `com.noryx.mobile.reminders.ReminderRescheduleReceiver` (`exported="false"`)

## 3. Permissions Requested vs Forbidden

**Requested:** `READ_CONTACTS`, `RECORD_AUDIO`, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_MICROPHONE`, `POST_NOTIFICATIONS`, `INTERNET` (policy-gated), `VIBRATE`, `RECEIVE_BOOT_COMPLETED`, `SCHEDULE_EXACT_ALARM` (optional special access, inexact fallback by default), `CAMERA` (solely for flashlight torch via `CameraManager`).

**Explicitly NOT requested:** `CALL_PHONE`, `SEND_SMS`, `READ_SMS`, `READ_CALL_LOG`, `MANAGE_EXTERNAL_STORAGE`, `QUERY_ALL_PACKAGES`, `ACCESS_FINE_LOCATION`, `ACCESS_COARSE_LOCATION`.

## 4. Known Residual Risks & Open Items

1. **Signing:** Debug APK is signed with Android Debug keystore. Release APK requires owner's production keystore outside source control; never distribute debug-signed builds as production releases.
2. **Gmail OAuth:** `gmail.readonly` and `gmail.compose` are restricted Google scopes; production rollout requires registering the owner's `com.noryx.mobile` Android OAuth client + SHA-1 fingerprint in Google Cloud and completing Google verification.
3. **Database dual-adapter note:** `NoryxDatabase` (`noryx_local.db`, v2, sqflite) holds Flutter notes, reminders, `memories`, and `document_grants`. `LocalWorkspaceDatabase` (`noryx_workspace.db`, SQLiteOpenHelper) serves native M014/M016 workspace/router operations. Unifying both onto a single physical SQLite file is recommended before final production release if cross-screen note sharing is required.
4. **Physical Realme testing:** Not yet executed (no device attached over USB ADB). BiometricPrompt, Keystore strong auth, microphone FGS behavior under Realme ColorOS battery optimization, GGUF thermal throttling, and real sherpa-onnx/speaker model accuracy remain pending hardware verification.
