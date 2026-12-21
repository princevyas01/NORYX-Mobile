# NORYX Mobile — Dependency & License Inventory (M017)

Generated: 2026-12-21 from resolved `pubspec.lock` and `android/app/build.gradle.kts`.

## 1. Key Flutter / Dart Dependencies

| Package | Resolved Version | Purpose | License |
|---|---|---|---|
| `sherpa_onnx` (+ platform sub-packages) | `2.0.4` | Offline KWS / VAD / ASR / TTS native FFI runtime | Apache-2.0 |
| `llama_flutter_android` | `0.2.6` | Android llama.cpp GGUF inference plugin | MIT (verify publisher/native `.so` before release — marked unverified publisher on pub.dev) |
| `sqflite` | `2.4.8` | Local SQLite database (`noryx_local.db` v2) | BSD-2-Clause |
| `flutter_secure_storage` | `10.3.4` | Keystore-backed credential storage (pinned for `win32 ^5.9.0` compatibility with `file_picker`) | BSD-3-Clause |
| `file_picker` | `10.3.10` | User-initiated local model file selection | MIT |
| `permission_handler` | `13.1.1` | Runtime permission status/requests | MIT |
| `http` | `1.7.0` | Abortable, redirect-disabled HTTPS client for optional Gemini | BSD-3-Clause |
| `crypto` | `3.0.8` | SHA-256 verification for model packs and digests | BSD-3-Clause |
| `path_provider` | `2.1.7` | App-private storage directory resolution | BSD-3-Clause |
| `path` | `1.9.1` | Safe cross-platform path joining | BSD-3-Clause |
| `flutter_lints` (dev) | `6.0.0` | Dart static analysis rules | BSD-3-Clause |

## 2. Direct Android / Gradle Dependencies

| Artifact | Version | Purpose | License |
|---|---|---|---|
| `androidx.core:core-ktx` | `1.15.0` | Android core Kotlin extensions | Apache-2.0 |
| `androidx.fragment:fragment-ktx` | `1.8.6` | `FragmentActivity` host support for `BiometricPrompt` | Apache-2.0 |
| `androidx.biometric:biometric` | `1.1.0` | Strong biometric authentication-per-use prompt | Apache-2.0 |
| `com.tom-roush:pdfbox-android` | `2.0.27.0` | Offline text-based PDF text extraction (M014) | Apache-2.0 |
| `com.google.android.gms:play-services-auth` | `22.0.0` | Google Identity `AuthorizationClient` for Gmail OAuth (M015) | Google Play Services Terms (proprietary redistributable SDK) |

## 3. Android Build Toolchain

- Flutter `3.47.4` (stable), Dart `3.13.3`
- OpenJDK `17.0.2`
- Gradle `9.5.0`, AGP `9.3.1`, Kotlin `2.4.20`
- `compileSdk = 37`, `targetSdk = 35`, `minSdk = 26`, `ndkVersion = "28.2.13676358"`

## 4. Bundled Model Weights

**None.** No third-party AI model weights are bundled inside the source ZIP or APK. Users import models locally via SAF with SHA-256 integrity checks and license acknowledgement.
