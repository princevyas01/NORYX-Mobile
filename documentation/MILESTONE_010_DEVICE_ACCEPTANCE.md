# M010 — Physical realme device acceptance runner

**Status:** Device-acceptance runner and safety gates implemented; unit-tested with mocked ADB responses. No physical phone was attached, so real ADB discovery, APK installation, launch, logcat, reminders, microphone or OEM behavior are NOT VERIFIED.

## Default behavior is read-only

Run from the project root:

```powershell
python tooling/acceptance_tools.py device --output-dir test-artifacts/device
```

The command:

- Requires exactly one authorized USB ADB device, or an exact `--serial` when several devices are connected.
- Rejects emulator, network ADB and non-realme devices.
- Verifies realme by manufacturer/brand or the common `RMX` model prefix.
- Collects hardware/OS, ABI, memory, storage, battery, thermal, CPU and GPU-property snapshots.
- Omits the ADB serial from the Markdown report.
- Does not install, launch, change settings, grant permissions, start the microphone, make calls, send messages/emails or run stress tests.

If the handset is not recognized as realme, the tool stops. Do not bypass that check by guessing its model.

## Explicit install and launch

Only after M009 has produced and verified the APK:

```powershell
python tooling/acceptance_tools.py device `
  --apk build/app/outputs/flutter-apk/app-debug.apk `
  --sdk-root "$env:ANDROID_SDK_ROOT" `
  --install `
  --launch `
  --output-dir test-artifacts/device
```

`--install` is the only path that runs `adb install -r`; the APK is verified again immediately beforehand. `--launch` runs the NORYX launcher only after `pm path com.noryx.mobile` confirms the package is installed. Install and launch are separate explicit flags. There is no automatic uninstall or app-data clear.

For an already-installed build, use `--launch` without `--install` after confirming the device identity. Launch captures a filtered logcat snapshot. Review it before sharing because platform logs can contain app and device details.

## Device scenario acceptance

After installation, use `documentation/DEVICE_TEST_PLAN.md` to exercise safe flows manually. This runner does not make real calls or send communications. It does not automatically grant permissions. Check the M006 KWS diagnostic stop behavior and M008.1 reminder recovery only after the app starts correctly.

## Pre-install compatibility follow-up

See `documentation/MILESTONE_0101_PREINSTALL_COMPATIBILITY.md`. The installer now refuses an APK before `adb install` if the device API is unknown/below `minSdk`, or if a native APK has no matching supported device ABI. Native command timeout errors are sanitized and fail closed.

## Tests performed

`tooling/test_acceptance_tools.py` contains 25 deterministic tests covering APK metadata/signature/alignment command orchestration, APK corruption and package mismatch, ADB parser state, USB-only device selection, duplicate targets, emulator/network rejection, realme identity, serial omission, read-only non-install behavior, package-present launch gating and logcat capture.

All 25 passed with fake command runners and synthetic APK metadata. Two additional tests verify exact serial selection and the CLI install opt-in/no-install path. These tests validate decision logic, not ADB protocol behavior or a real handset.
