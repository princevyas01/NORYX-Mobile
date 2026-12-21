# NORYX Mobile — Authoritative Project State

**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Canonical Workspace:** `E:\noryx\NORYX_WORK\canonical`  
**Git Branch:** `integration/m0102-m017-completion` (`34610eb` release signing commit; uncommitted diagnostic `buildType` `diagNoAccessibility` in `build.gradle.kts` + `src/diagNoAccessibility/AndroidManifest.xml`)  
**Physical Device Verified:** `realme RMX3853` (`RE606FL1`, Android `16` / API `36`, `SM7675`, `arm64-v8a`, ~7.1 GiB RAM)

## Differential Install & Runtime Findings

- `app-release.apk` (with `NoryxAccessibilityService`): Play Protect `VERIFICATION_ALLOW`, ColorOS `stdsp` `risk_level=10` / `auto_interception=0`, `InstallGuideActivity` returned `notify_result_code=100` → `INSTALL_FAILED_VERIFICATION_FAILURE`.
- `app-diagnostic-no-accessibility.apk` (only `NoryxAccessibilityService` removed): Play Protect `VERIFICATION_ALLOW`, ColorOS `stdsp` `risk_level=10` / `auto_interception=0`, `InstallGuideActivity` returned `notify_result_code=201` → **INSTALLED** (`pm path com.noryx.mobile` confirmed).
- Live app startup on RMX3853: `COLD` `400 ms`, `TOTAL PSS: 95,486 kB`, zero crashes/ANRs, `Home`, `More`, and `Diagnostics` visually verified.
- Reports updated: `E:\noryx\NORYX_FINAL\reports\APK_PREINSTALL_AUDIT.md`, `INSTALLATION_DIAGNOSTICS.md`, `DEVICE_TEST_REPORT.md`.

## Exact Next Actions

1. On RMX3853, verify runtime permissions via **More → Permissions** and import local model files via **More → Model manager (M013)** (no auto-download by design).
2. Re-test `app-release.apk` while explicitly tapping Allow on ColorOS `InstallGuideActivity` if the full AccessibilityService build is desired.
3. Update static capability label in `DiagnosticsScreen` (`"Gmail: Not implemented"` → reflects M015 wired Gmail OAuth).
4. Complete real-model benchmarking (KWS/ASR/TTS/speaker/GGUF), BiometricPrompt QA, and Gmail OAuth testing once user supplies model files and Cloud OAuth client config.
