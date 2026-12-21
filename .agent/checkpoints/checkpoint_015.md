# Checkpoint 015 — M006 AudioRecord lifecycle and correlated stop review

**Date:** 2026-12-20
**Project:** NORYX Mobile (`com.noryx.mobile`)
**Stage:** source implementation reviewed; build/runtime/device acceptance not verified.

## Scope completed

- All `AudioRecord` calls (minimum buffer query, builder construction, recording start, blocking read, stop and release) execute off the Service main thread.
- Process-wide reader reservation is acquired with the exact owning Service, capture ID and Thread before starting the worker.
- Startup cancellation is checked after minimum-buffer query, recorder construction and recording start.
- Stop/release dispatch remains off-main. The capture owner performs one guarded release attempt; a daemon watcher joins the exact reader off-main and only then clears the reservation and publishes correlated STOPPED.
- Foreground notification remains visible as `NORYX is stopping` while the reader is live. Re-arm is refused while the previous lease remains.
- Stop-worker creation/start failure emits `AUDIO_STOP_DISPATCH_FAILED`, retains the reservation and withholds terminal acknowledgement. A later explicit Stop retries against the retained owner.
- Pending waiter IDs are snapshotted under the process lock. A stopping service sweeps a dead lease before attaching a new waiter; a new service cannot open a second reader while the old lease remains.
- EventChannel cancellation and Activity destruction use the reader-safe stop path. Pending START requests are cancellation-marked, a pending request without a reader is settled before service cancellation, and late `ACTION_START` is rejected.
- Source assertions added for the concurrency fixes.

## Changed files in this checkpoint

- `android/app/src/main/kotlin/com/noryx/mobile/VoiceCaptureService.kt`
- `android/app/src/main/kotlin/com/noryx/mobile/MainActivity.kt`
- `tooling/verify_workspace.py`
- `documentation/MILESTONE_006_KWS_AUDIO.md`
- `README.md`
- `PROJECT_STATUS.md`
- `TEST_RESULTS.md`
- `DELIVERY_REPORT.md`
- `.agent/STATE.md`, `MASTER_PLAN.md`, `TASK_TRACKER.md`, `WORKLOG.md`, `DECISIONS.md`, `RESEARCH.md`, `TEST_REPORT.md`, `RESUME.md`, `BUILD_STATE.json`, `recovery/LAST_KNOWN_GOOD.md`

## Verification

- Static checker: **120/120 PASS**.
- Source packager tests: **6/6 PASS**.
- Python AST: **3/3 PASS**.
- Android XML: **7/7 PASS**.
- JSON: **2/2 PASS**.
- Pubspec YAML: PASS.
- Relative Dart imports: **71/71 resolved**.
- Gradle bootstrap shell syntax/checksum references: PASS.
- `git diff --check`: PASS.
- Kotlin compiler invocation without Android/AndroidX/Flutter classpaths failed on unresolved platform symbols; zero syntax-pattern diagnostics were observed. This is not a compile pass.
- 95 Dart test cases declared, **NOT RUN**.

## Environment and blockers

Available: Python 3.13.5, OpenJDK 21.0.12, Kotlin compiler 1.9.0, Git. Missing: Flutter, Dart, Android SDK/`android.jar`, Gradle executable, ADB, PowerShell and realme phone. No Pub lockfile, APK, KWS model weights, physical-device report or performance benchmark exists.

## Exact next step

On Windows run `tooling\verify_build_environment.ps1`, discover/authorize the physical realme device with `tooling\collect_device_report.ps1`, then run `tooling\verify_and_build.ps1`. Resolve real dependency/analyzer/test/Gradle issues. After APK build, instrument native start/stop and the actual KWS graph on the phone. Keep production voice commands disabled pending owner speaker authentication and full post-wake implementation.
