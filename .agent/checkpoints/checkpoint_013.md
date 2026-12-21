# Checkpoint 013 — M006 native stop-dispatch failure-path hardening

**Date:** 2026-12-20  
**Project:** NORYX Mobile (`com.noryx.mobile`)  
**Stage:** M006 source implemented and structurally checked; SDK/runtime/device acceptance blocked.  
**Git:** new local snapshot repository will be initialized after this checkpoint; no upstream history supplied.  
**APK:** none. **Pub lockfile:** none. **KWS model weights:** none.

## Work completed in this checkpoint

1. Re-ran `tooling/verify_workspace.py`; found one false negative caused by an exact string match spanning a line-broken Kotlin comment. Fixed the comment and re-ran.
2. Reviewed `VoiceCaptureService.stopCapture()` failure handling. Removed the direct main-thread fallback to `AudioRecord.stop()`/`release()` when `NORYX-AudioStop` worker creation/start fails.
3. On stop-worker dispatch failure, reset `recorderStopRequested` while the same recorder remains current, emit `AUDIO_STOP_DISPATCH_FAILED`, retain the process-wide reader lease and withhold STOPPED.
4. Extended `requestStop()` so a later explicit stop resolves the retained process lease's old Service owner and calls its stop routine again before `context.stopService`. It does not start a replacement Service.
5. Added static checks for: stop failure retry, absence of main-thread AudioRecord stop/release/join in `stopCapture`, reader-finally release before exit-watcher scheduling and lease completion only for the matching dead thread.
6. Updated `README.md`, M006 audio documentation, task tracker, authoritative state, resume prompt, last-known-good report, delivery report, test report, project status, development log and both JSON build-state files.

## Executed verification

- `PYTHONDONTWRITEBYTECODE=1 python3 -B tooling/verify_workspace.py`: **108/108 PASS**.
- `PYTHONDONTWRITEBYTECODE=1 python3 -B -m unittest tooling.test_package_source -v`: **6/6 PASS**.
- Python `ast.parse` for `verify_workspace.py`, `package_source.py`, `test_package_source.py`: **3/3 PASS**.
- Android XML: 7/7 parse.
- Project JSON: 2/2 parse.
- `pubspec.yaml`: YAML syntax parse.
- Relative Dart import targets: 71 resolved.
- `sh -n android/gradlew`: PASS.
- Gradle SHA reference consistency: PASS.

## Remaining known source limitation

`AudioRecord.getMinBufferSize()`, builder construction and `startRecording()` remain synchronous within the Service start callback. They have not been moved to a worker or tested. This should be addressed using a cancellable startup/reader lease state machine after a real Android toolchain is available. The STOPPED protocol only attests that the specific reader thread exited and the release path was attempted; it does not prove every OEM audio driver released all hardware state.

## Not run

95 Dart test cases are declared but not run. Flutter/Dart, Android SDK/`android.jar`, Gradle executable, ADB, PowerShell and a physical realme phone are unavailable. No dependency resolution, Kotlin/Android compile, APK, native sherpa load, actual ONNX inference, microphone test, physical-device report, latency, false-accept/reject, thermal or battery result exists.

## Exact next action

On Windows, run `tooling\\verify_build_environment.ps1`, connect/authorize the realme handset, run `tooling\\collect_device_report.ps1`, then `tooling\\verify_and_build.ps1`. Fix actual Pub/analyzer/test/Gradle failures, generate a real lockfile, move AudioRecord startup off the Service main thread with tests, then instrument real AudioRecord/KWS stop behavior on the target handset.
