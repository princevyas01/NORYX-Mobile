# NORYX Mobile — Authoritative Project State

**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Canonical Workspace:** `E:\noryx\NORYX_WORK\canonical`  
**Git Branch:** `integration/m0102-m017-completion`  
**Physical Device Verified:** `realme RMX3853` (`RE606FL1`, Android `16` / API `36`, `SM7675`, `arm64-v8a`, ~7.1 GiB RAM)  
**Updated:** 2026-12-21T22:57+05:30

## Verified Host & Build Status

- `flutter analyze`: **0 errors, 0 warnings** (25 info lints)
- `flutter test`: **164/164 passed**
- Overlay v1.6.1 contract tests: **243/243 passed**
- `app-release.apk` (full release with `NoryxAccessibilityService`): `162,797,827` B · `v2+v3` RSA-4096 verified · 16 KB `zipalign` OK · SHA-256 `E74888B4D8F3955629F14F96CC55C322BCE731A2BCAF9CA97460476536DE75C3`
- `app-diagnostic-no-accessibility.apk` (isolated diagnostic variant): `162,797,684` B · `v2+v3` RSA-4096 verified · 16 KB `zipalign` OK · SHA-256 `DDEEA5EEFAF865AD23EAB34534E56664E31DFFB03A8753BC62FD8165CD6B9C48`

## Completed Changes Since Initial Device Launch

1. Fixed missing `Scaffold` wrappers (eliminated giant red yellow-underlined text) on `noryx_model_manager_screen.dart`, `noryx_gemini_settings_screen.dart`, and `noryx_gmail_access_screen.dart`.
2. Added **Permissions** and **Models** quick-setup buttons directly on `HomeScreen` (`rmx3853_v2_home.png` verified live on RMX3853).
3. Added explicit user-initiated HTTPS GGUF downloader + verified catalog (`Qwen2.5 0.5B`, `1.5B`, `3B Instruct Q4_K_M`) with custom HTTPS link input, cancel support, HTTPS-only redirect validation, `text/html` rejection, GGUF header validation, SHA-256 verification, and auto-connect to `LocalLlmService`.
4. Calibrated hardware-fit badges against live `totalRamBytes` / `availableRamBytes` using the exact `LocalRuntimePolicy` 20% (min 1.25 GiB) reserve so `Qwen2.5 0.5B` shows ready immediately on ~2.7 GiB free while `1.5B`/`3B` report exact free RAM needed.
5. Added public Android OpenGL ES and Vulkan hardware-level telemetry in `MainActivity.kt`, `DeviceSnapshot`, and `ModelsScreen` (explicitly noting `libggml-vulkan.so` is not bundled in `llama_flutter_android 0.2.6`, so inference is CPU-only).
6. Updated stale `"Gmail: Not implemented"` label in `DiagnosticsScreen`.

## Pending Physical Device Steps (Device Unplugged at 22:51)

1. Reconnect **realme RMX3853** over USB and run `adb install -r E:\noryx\NORYX_FINAL\artifacts\app-diagnostic-no-accessibility.apk` (or `app-release.apk`, tapping Allow on ColorOS `InstallGuideActivity`).
2. Confirm updated **Model manager** shows OpenGL ES, Vulkan hardware level, and `Qwen2.5 0.5B` as ready now.
3. Download `Qwen2.5 0.5B Instruct (Q4_K_M)` in-app and run an offline prompt in **Assistant** to benchmark tok/s, peak PSS, and thermal behavior.
4. Grant Microphone/Notifications/Contacts/Camera in **Permissions** and test wake-word diagnostic, `BiometricPrompt`, torch, dialer/SMS composer, reminders, and SAF PDF/DOCX extraction.
