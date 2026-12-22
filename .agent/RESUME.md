# RESUME EXISTING PROJECT IN AGENTIC EXECUTION MODE

NORYX Mobile (`com.noryx.mobile`) is rebuilt (`arm64-v8a`), verified (`167/167` Dart tests, `0` analyze errors/warnings, RSA-4096 `v2+v3` signed, 16 KB `zipalign` OK), and **installed live on realme RMX3853 (`e5faa267`)**.

- Canonical workspace: `E:\noryx\NORYX_WORK\canonical` (branch `integration/m0102-m017-completion`)
- Release keystore: `E:\noryx_signing\noryx-release.jks` (outside Git and source ZIPs — never print/commit)
- Artifacts:
  - `E:\noryx\NORYX_FINAL\artifacts\app-release.apk` (`665CCFB9...`, full release with `NoryxAccessibilityService`, copied from `build/app/outputs/apk/release/app-release.apk`)
  - `E:\noryx\NORYX_FINAL\artifacts\app-diagnostic-no-accessibility.apk` (`78EDF31A...`, **installed on RMX3853**, cold launch `449 ms`)
- Source ZIP: `E:\noryx\NORYX_FINAL\NORYX_MOBILE_FLUTTER_INTEGRATED_SOURCE.zip`
- Reports & screenshots: `E:\noryx\NORYX_FINAL\reports\` (`DEVICE_TEST_REPORT.md`, `v3_home.png`, `v3_models_top.png`, `v3_models_llm.png`, `v3_models_roles.png`, `v3_models_roles2.png`, `v3_assistant.png`)

**Next exact engineering steps:**
1. Run one uninterrupted live `Qwen2.5 0.5B` prompt in **Assistant** on RMX3853 and record latency/peak PSS/thermal behavior.
2. Download the Zipformer2 KWS pack in-app, grant Mic + Notifications, and verify Security Centre → `Start wake test`.
3. Wire live `sherpa_onnx` FFI runtimes for **VAD**, **Whisper ASR**, **Piper/Kokoro TTS**, and **WeSpeaker embedding extraction** (keep speaker matching low-trust personalization only).
4. Fix the minor `"Inference backend"` dropdown label wrap in `ModelsScreen._runtimeCard()`.
5. Unify `noryx_local.db` and `noryx_workspace.db` when ready, and verify `app-release.apk` install with explicit Allow on ColorOS `InstallGuideActivity`.
