# Milestone 004: physical realme device discovery

## Purpose

Collect factual handset capabilities before choosing or bundling any local model. The phone model was not specified in the project brief. Do not assume an SoC, Android API, ABI, Android-reported kernel-accessible system RAM or accelerator.

## Safe discovery

1. On the realme phone, enable Developer options and USB debugging.
2. Connect by USB, unlock the phone, and accept the computer's Android debugging RSA prompt.
3. On Windows, run `adb devices -l`. The handset must show `device`, not `unauthorized` or `offline`.
4. From the extracted project root, run:

```powershell
.\tooling\collect_device_report.ps1
```

If multiple devices are attached, specify the target serial. The serial is only used in memory and is deliberately omitted from the written report:

```powershell
.\tooling\collect_device_report.ps1 -Serial 'SERIAL_FROM_ADB_DEVICES'
```

The script requires the selected ADB transport to be identified as USB, refuses emulators and obvious wireless-debugging serials, and identifies the handset as realme using manufacturer, brand or the common `RMX` model prefix. It does not install NORYX, make calls, change settings, root the phone or run stress tests. The saved report deliberately omits the ADB serial.

## Captured information

- Manufacturer, brand, exact model and device codename.
- SoC model/manufacturer, board platform and Android hardware properties where exposed by the OEM firmware.
- Android release, API level and security patch.
- Primary ABI and supported ABI list.
- CPU core-present range, CPU information and exposed maximum-frequency sysfs values.
- Kernel-reported system RAM (`MemTotal`) and current available-memory snapshot (`MemAvailable`) from `/proc/meminfo`.
- `/data` storage size/free space from `df`.
- SurfaceFlinger rendering/GPU summary lines.
- Selected OpenGL ES, EGL, Vulkan and OEM GPU system properties, where exposed.
- Android system feature flags and services matching neural-network/Vulkan/GPU terms.
- Battery, thermal-service and hardware-property snapshots.

Results go to `test-artifacts/device/DEVICE_REPORT.md` and adjacent raw text captures. These are local build artifacts and are not included in a source ZIP produced from a clean checkout.

## Interpretation constraints

- Use kernel-visible `MemTotal` as the best unprivileged memory observation. It can differ from the advertised installed-RAM figure because reserved physical regions may not be included. Do not use virtual RAM expansion figures for model-size decisions.
- `MemAvailable` changes with running apps and is not a fixed RAM capacity.
- `ro.soc.model`, `ro.soc.manufacturer` and GPU details can be hidden or incomplete on OEM firmware. Cross-check the model/codename against official realme specifications where possible.
- A Vulkan feature flag or NNAPI service name only indicates advertised presence. It does not establish a compatible delegate, driver quality, throughput or stability.
- A point-in-time battery/thermal dump does not establish battery capacity health, sustained thermal throttling or safe long-duration background listening. `dumpsys battery` health/status fields are observations, not a battery-health certification.
- The script does not identify RAM expansion. No virtual-memory number is used to pick model weights.

## After discovery

Only after the report is inspected:

1. Select candidate runtime/model artifacts for the observed ABI and Android API.
2. Verify each candidate's exact upstream license and provenance.
3. Benchmark model loading, peak native memory, inference latency, tokens/second, audio real-time factor, idle drain and sustained thermal behavior on the physical handset.
4. Set conservative resource admission thresholds and unload behavior from measurements.
5. Keep unsupported or unmeasured accelerators disabled. Do not silently switch CPU/GPU/NNAPI delegates.

The build script's optional install/launch smoke test is separate from this discovery step. Do not mark milestone 004 complete until the report has real handset output and the device identity is reviewed.
