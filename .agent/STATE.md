# NORYX Mobile — Authoritative Project State

**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Canonical Workspace:** `E:\noryx\NORYX_WORK\canonical`  
**Git Branch:** `integration/m0102-m017-completion` (baseline tag: `m0102-host-baseline` @ `562312c`)  
**Updated:** 2026-12-21  

## Stage & Completion Status

| Milestone | Implementation | Tests | Build | Device |
|---|---|---|---|---|
| **M010.2** | DONE (baseline `562312c`) | 156/156 Dart tests PASS | Baseline debug APK verified (`8B774140...`) | PENDING (no device connected) |
| **M011** | INTEGRATED (`speaker/`, `NoryxSpeakerBridge`, `speaker_eval_stratified.py`) | Bridge contract tests + overlay tests PASS | Compiled in integrated APKs | PENDING (needs audio/model & Realme) |
| **M012** | INTEGRATED (`voice/`, `NoryxVoiceBridge`, `NoryxVoiceForegroundService`, `VoiceCaptureService`) | Baseline KWS/PCM tests PASS | Compiled in integrated APKs | PENDING (needs model weights & Realme) |
| **M013** | INTEGRATED (`resource/`, `GgufHeaderValidator`, `ModelLeaseRegistry`, `llama_flutter_android:0.2.6`) | GGUF + admission tests PASS | Compiled in integrated APKs | PENDING (needs GGUF model & Realme) |
| **M014** | INTEGRATED (`database/`, `documents/`, `reminders/`, `noryx_database.dart` v2, `NoryxMemoryScreen`) | Overlay contract tests PASS | Compiled in integrated APKs | PENDING (needs device DB/SAF/alarm QA) |
| **M015** | INTEGRATED (`cloud/`, `AndroidSecretVault`, `GoogleIdentityGmailAuthProvider`, `play-services-auth:22.0.0`, Gemini + Gmail UI) | Gemini policy + 243 overlay tests PASS | Compiled in integrated APKs | PENDING (needs OAuth client & test account) |
| **M016** | INTEGRATED (`actions/`, `BiometricPerUseSigner`, `FlutterFragmentActivity`, `NoryxOperatingAgentScreen`) | Action security + bridge contract tests PASS | Compiled in integrated APKs | PENDING (needs Realme BiometricPrompt QA) |
| **M017** | DONE (audits, reports, source ZIP, SHA-256 checksums) | 161/161 Dart tests PASS, 0 analyze errors | Debug + debug-signed Release APKs built | PENDING (no Realme USB ADB attached) |

## Exact Next Actions (When Realme Device / Credentials Are Available)

1. Connect Realme phone over USB and accept USB debugging prompt (`adb devices -l`).
2. Install without wiping data: `adb install -r E:\noryx\NORYX_FINAL\artifacts\app-debug.apk`.
3. Launch and inspect logcat: `adb shell monkey -p com.noryx.mobile -c android.intent.category.LAUNCHER 1`.
4. Run real-device QA for permissions, microphone FGS, BiometricPrompt (`FlutterFragmentActivity`), flashlight, dialer/SMS composer, SAF PDF/DOCX extraction, reminders, and offline mode.
5. Import validated local KWS/ASR/TTS/speaker/GGUF model packs via SAF and benchmark latency, RAM/PSS, and thermals.
6. Register `com.noryx.mobile` Android OAuth client (debug SHA-1 `b6:3d:db:3c:b1:53:63:ed:94:a4:a6:d2:90:f6:a4:e8:3c:38:11:43`) in Google Cloud to live-test Gmail OAuth.
7. Supply production signing keystore (outside source control) to produce a true production-signed release APK.
