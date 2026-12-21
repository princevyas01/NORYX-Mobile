# Resume NORYX Mobile

RESUME THE EXISTING NORYX MOBILE PROJECT IN AGENTIC EXECUTION MODE. Do not recreate the app or repeat M001–M010.1.

## First inspect

1. `.agent/STATE.md`
2. `.agent/MASTER_PLAN.md`
3. `.agent/TASK_TRACKER.md`
4. Recent `.agent/WORKLOG.md` entries
5. `.agent/DECISIONS.md` and `.agent/RESEARCH.md`
6. `.agent/TEST_REPORT.md` and `BUILD_STATE.json`
7. `.agent/checkpoints/checkpoint_031.md`
8. `documentation/MILESTONE_009_BUILD_PIPELINE.md`, `documentation/MILESTONE_010_DEVICE_ACCEPTANCE.md` and `documentation/MILESTONE_0101_PREINSTALL_COMPATIBILITY.md`

## Current state

M009/M010/M010.1 source tooling exists. M010.1 checks APK minSdk against device API and native APK ABIs against supported device ABIs before `adb install`; unknown/incompatible evidence fails closed. Native command timeouts are sanitized and reported as controlled CLI failures. M010 remains read-only by default; install and launch are separate explicit flags.

## Mandatory next action

The authoring container lacks Flutter, Dart, Android SDK, Gradle executable, ADB, PowerShell and a physical realme handset. Do not start speaker verification until runtime acceptance. First on Windows run `tooling\verify_build_environment.ps1`, resolve host prerequisites, run `tooling\verify_and_build.ps1`, obtain a genuine Pub lockfile, format/analyze and execute all 156 Dart tests, then build and independently verify the debug APK. Next use read-only realme discovery, review device identity/resources, and only after review explicitly install/launch. Run physical M006/M007/M008.1 regression checks.

Preserve product boundaries: local-first, Gemini only with fresh task consent, exact-target `ACTION_DIAL`, no silent communications, no model auto-download, no broad permissions, no production voice commands without genuine owner authentication. Never fabricate build, APK, handset or elapsed-time results.
