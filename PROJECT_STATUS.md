# NORYX Mobile — project status

**Package:** `com.noryx.mobile`
**Stack:** Flutter/Dart + native Kotlin Android
**Latest source milestone:** M010.1 — APK/device compatibility preflight and command-boundary hardening.
**Source status:** M001–M010.1 cumulative source preserved. M010.1 refuses incompatible/unknown device API or ABI before APK install and sanitizes native command timeouts.
**Android build / runtime / realme acceptance:** NOT VERIFIED
**Production voice commands:** DISABLED

## Current state

M009 provides a build-only Windows Flutter/Pub/Gradle pipeline and independent APK metadata/signature/alignment/hash verification. M010 provides read-only USB realme discovery and separate explicit install/launch operations. M010.1 adds the pre-install check that compares the verified APK minimum API and native ABI set to the selected device API and supported ABIs. It also converts native command timeouts to sanitized controlled failures.

All install operations remain opt-in. ADB serials are omitted from persisted reports. The installer does not uninstall, clear app data, grant permissions, change settings, make calls, send messages/emails or run stress tests.

## Product security boundaries

- Voice commands remain disabled. M006 is a manually armed KWS diagnostic, not an authenticated command interface.
- `verifiedVoiceSession` remains denied until actual owner speaker verification and session-bound grants exist.
- Calls remain exact-target-confirmed `ACTION_DIAL`; no direct `ACTION_CALL`.
- Gemini remains disabled by default and requires fresh task consent.
- No model weights or APK are included in source packages.

## Verification actually performed

- M010.1 acceptance-tool tests: **25/25 PASS** using synthetic APK metadata and fake ADB/Build-Tools.
- Workspace source-contract checks: **168/168 PASS**.
- Source packager tests: **7/7 PASS**.
- Python AST/source compilation, Android XML, JSON/YAML syntax, 74 relative Dart import paths and shell syntax: see `.agent/TEST_REPORT.md` and checkpoint 031.
- 156 declared Dart tests: **NOT RUN**.
- Flutter/Pub resolution and real `pubspec.lock`: **NOT RUN**.
- PowerShell preflight/build scripts: **NOT RUN**.
- Android Gradle/APK build, real APK signature/alignment, ADB and physical realme: **NOT RUN**.

## Exact next acceptance action

On Windows 11 run `tooling\verify_build_environment.ps1`, resolve documented prerequisites, then `tooling\verify_and_build.ps1`. Inspect genuine Pub lockfile, formatter/analyzer output, all 156 Dart tests, generated APK and independent verification report. Connect the physical realme phone, run read-only discovery, review device evidence and then explicitly install/launch. M010.1 will preflight minSdk/API and native ABI compatibility before install.

## Recovery locations

- `.agent/STATE.md`: authoritative status and exact next action.
- `.agent/MASTER_PLAN.md`: roadmap.
- `.agent/TASK_TRACKER.md`: per-milestone implementation/verification state.
- `.agent/WORKLOG.md`, `DEVELOPMENT_LOG.md`: work history.
- `.agent/DECISIONS.md`, `.agent/RESEARCH.md`: decisions and sources.
- `.agent/TEST_REPORT.md`, `TEST_RESULTS.md`: executed evidence and unrun checks.
- `.agent/RESUME.md`: continuation prompt.
- `.agent/checkpoints/checkpoint_031.md`: latest source checkpoint.
