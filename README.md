# NORYX Mobile

Flutter + Kotlin Android application foundation for an offline-first mobile operating agent.

**Package:** `com.noryx.mobile`
**Current milestone:** 006, local wake-word diagnostic and bounded microphone transport, built on the Milestone 005 local GGUF foundation. Source implementation and structural checks are present. Flutter compilation, Dart tests and physical handset execution remain unverified.

## Important status

This workspace was generated from the project requirements supplied in the current conversation. The previously referenced `NORYX_Flutter_Workspace_Checkpoint_INCOMPLETE.zip` and Antigravity kit were not attached and did not appear in the Library lookup, so this codebase does not claim to contain or preserve their files.

The environment used to create these milestones did not have Flutter, Dart, Android SDK, Gradle, or ADB. Consequently dependency resolution, compilation, APK creation, installation and handset testing are still unverified. There is no APK in this package.

## Implemented across milestones 001 and 002

- Material 3 dark NORYX mobile interface.
- SQLite notes with search, edit and delete.
- Local reminders scheduled with Android `AlarmManager.setAndAllowWhileIdle` and shown with a notification receiver. This is not an exact alarm; Android may delay delivery during idle/power-saving conditions. Reboot rescheduling is not implemented.
- Allowlisted app launch for selected common Android apps.
- Local device information (model, ABI, RAM, storage, battery, thermal state).
- Contact search gated by `READ_CONTACTS` permission.
- Explicit call confirmation and `ACTION_DIAL` only. NORYX never performs a direct call.
- Optional user-enabled AccessibilityService to read visible accessible text and perform back/home/recents or exact text clicks. The service is exported for Android system binding but protected by the signature-level `BIND_ACCESSIBILITY_SERVICE` permission. Password nodes are excluded.
- Import of user-provided model files and SHA-256 manifest.
- Milestone 005 adds bounded GGUF v2/v3 header inspection, architecture/context/KV metadata, self-declared license display, resource admission based on Android-reported kernel-accessible/available system memory and threshold, low-memory/thermal/ABI checks, serialized native load/generate/unload, runtime telemetry monitoring, CPU-only llama.cpp wiring and on-demand model selection. The model parser does not verify tensor descriptors or weights; native build, model compatibility and inference remain unverified.
- Milestone 006 adds a deliberately limited wake-word diagnostic: user-imported and hash-verified sherpa Zipformer2 KWS pack, strict chunk/checkpoint filename matching, keyword/token validation, transactional model replacement and recovery, ARM/RAM/thermal admission, isolate-owned CPU-only sherpa worker, bounded PCM16 EventChannel transport, native visible microphone foreground service and automatic stop on wake/error. See `documentation/MILESTONE_006_KWS_AUDIO.md`.
- Secure Gemini key storage is separate from a persisted integration switch that defaults to disabled. The service blocks validation and generation while disabled and rechecks immediately before HTTP dispatch. Key validation has separate approval; each task displays the exact text, reason and destination and requires fresh single-use approval. No automatic cloud fallback.
- Persistent agent state, task tracker, work log, decisions, tests and resume instructions under `.agent/`.


## Milestone 005: local GGUF runtime foundation

The latest source milestone adds the bounded GGUF metadata parser, conservative RAM/KV/thermal admission policy, per-task native model load and unload, periodic resource guard, CPU thread policy, on-demand model selection, and app-background/memory-pressure unload hooks. Read `documentation/MILESTONE_005_LOCAL_RUNTIME.md` for the precise parser boundary, admission formula, timeout cleanup behavior, dependency risk, test coverage and acceptance limitations. The model weights remain user-imported; no weights are bundled.

The `llama_flutter_android` dependency is pinned to `0.2.6` exactly and remains provisional. Its 0.2.6 changelog claims `GGML_VULKAN` is compiled into the native `.so`, adds GPU detection, and fixes reported native disposal/streaming defects. Pub.dev marks the uploader unverified. GPU/Vulkan offload remains disabled until the exact resolved archive and ABI-specific native libraries are audited and the physical handset is tested. A passed RAM heuristic does not guarantee that native allocation will succeed.

## Milestone 006 safety boundary

- Microphone permission and microphone foreground-service permissions are declared because the explicitly user-armed diagnostic now needs them. Stopped state does not start capture. There is no boot receiver or automatic arming.
- Android microphone foreground service starts only while the MainActivity is resumed, the EventChannel consumer is attached, and microphone permission plus NORYX's notification-visibility policy are satisfied. Android 13+ does not technically require `POST_NOTIFICATIONS` to launch an FGS, but NORYX requires it so the ongoing drawer notification and Stop control are visible.
- Raw audio is transient in memory and not written to the runtime journal or filesystem by this feature. The diagnostic stops at wake detection.
- The KWS pack is CPU-only. RAM/thermal thresholds are guardrails, not guarantees. A keyword hit stops capture immediately; it never starts command capture. Actual audio latency, false accepts/rejects, CPU/battery and thermal behavior require testing on the physical realme device.
- All AudioRecord hardware calls stay off the Android Service main thread. The `NORYX-AudioCapture` owner thread performs buffer query, construction, `startRecording`, blocking reads and the guarded release; stop attempts are dispatched to a separate `NORYX-AudioStop` daemon, with a final owner-thread fallback when required. Startup cancellation is checked after slow initialization stages.
- Native stop uses a process-wide reader lease, correlated session IDs and an off-main stop/release worker. The foreground notification remains visible in a stopping state until the exact reader thread exits and the release path has been attempted. If worker dispatch fails, NORYX withholds STOPPED and a later explicit stop can retry against the retained old Service owner. Reader-exit, stale-lease re-arm, pending-start cancellation and consumer-detach behavior are structurally reviewed but not validated on an OEM AudioRecord driver.

## Explicitly unavailable

- Production voice commands remain disabled. Milestone 006 exposes only a clearly labelled KWS diagnostic in Security Centre after an explicit user tap, permission grants and resource admission. While that diagnostic is armed, Android captures microphone audio in a visible foreground service; it stops on a detected wake phrase or any error. It does not capture a following command, authenticate the owner, run ASR/TTS, invoke Gemini or execute actions. `VoiceAuthService.isOperational` remains false and the production controller refuses voice arming.
- Gmail OAuth and Gmail API are not implemented. A Gemini API key does not grant mailbox access.
- Routines are not executable.
- Flashlight and media controls are not yet included.
- No model weights are included. Model files imported through the manager are not automatically runtime-compatible or license-cleared.
- No release signing key is included.

## Requirements

- Flutter stable 3.50.1 or later and Dart 3.14.0 or later. Flutter 3.50.1 is the minimum because the official Flutter migration guide documents Android regressions in 3.50.0 and recommends 3.50.1 or later.
- Android Gradle Plugin 9.3.1, Gradle 9.5.0, Kotlin Gradle Plugin 2.4.20, Java 17, compile SDK 36, NDK r27.
- Android Studio with Android SDK Platform 36, Build-Tools 36.0.0, Command-line Tools and NDK r27.0.12077973 installed. Platform-Tools/ADB are required only for the separate physical-device acceptance step.
- Current `targetSdk` is API 35 for the direct-sideload validation pass. Before Google Play submission, migrate to target API 36 and run target-36 behavior tests. New Google Play apps/updates have required API 36 since 2026-08-31.
- Java 17 for the Android build; Android Studio's bundled JDK is recommended. Python 3.10+ is used by the dependency-free APK artifact verifier and device acceptance runner.
- A physical Android handset for device validation. Do not use an emulator as a replacement for microphone, battery, thermal or OEM background behavior tests.

Flutter's Android setup guide: https://docs.flutter.dev/platform-integration/android/setup

## Build on Windows

1. Install Flutter 3.50.1 or later (stable), Android Studio, Android SDK Platform 36, Android SDK Command-line Tools, and NDK `27.0.12077973`. Install JDK 17 or later; JDK 17 is the pinned bytecode target. Install Python 3.10+.
2. Run `tooling\verify_build_environment.ps1` in PowerShell. Resolve every failed build prerequisite before building. ADB is intentionally optional at this stage.
3. From this directory, run `tooling\verify_and_build.ps1` in PowerShell. The script resolves dependencies, requires a genuine Pub-generated `pubspec.lock`, formats, analyzes, runs all Dart tests, builds the debug APK, then verifies package identity, SDK levels, signature, ZIP alignment and SHA-256. It does not query ADB or install/launch anything.
4. For read-only phone discovery, install Android SDK Platform-Tools, enable USB debugging on the realme phone, connect and approve the RSA prompt, then run `python tooling/acceptance_tools.py device --output-dir test-artifacts/device`. The runner requires an authorized USB realme device and omits its ADB serial from the report. Before installation, it also checks APK minSdk against device API and APK native ABIs against supported device ABIs; unknown or incompatible values block installation.
5. After reviewing the APK verification report and device identity, explicitly install and launch with `python tooling/acceptance_tools.py device --apk build/app/outputs/flutter-apk/app-debug.apk --sdk-root "$env:ANDROID_SDK_ROOT" --install --launch --output-dir test-artifacts/device`. Without `--install`, the runner never installs. Without `--launch`, it never launches.
6. Exercise the manual scenarios in `documentation/DEVICE_TEST_PLAN.md`. No automated step makes a call, sends an email/message, grants permissions or changes Android settings.

The Gradle launcher in `android/gradlew` and `android/gradlew.bat` is a project-specific bootstrap script, not the standard Gradle wrapper JAR: it downloads the pinned Gradle 9.5.0 distribution and checks its SHA-256 before execution. This avoids pretending a wrapper JAR was generated when it was unavailable in the creation environment. Flutter's generated `local.properties` is still needed. The configured Android plugin versions and package constraints still require validation using the installed Flutter/Gradle toolchain. `flutter pub get` and the first build are the authoritative compatibility check.

## Audit journal

Action authorization uses an app-private JSONL journal. Appends and recent reads are serialized; individual records are capped at 8 KiB; the active file rotates at 256 KiB while retaining one previous segment; recent reads are capped at 500 lines. Mandatory pre-dispatch audit failures block the associated action. The journal is not encrypted or tamper-proof and should not be treated as forensic evidence.

## Privacy and security

- Default routing is local. No automatic Gemini fallback exists.
- A Gemini API key is stored via `flutter_secure_storage`; storing a key does not enable the integration or approve inference. Gemini integration defaults to disabled. A separate explicit switch enables the integration. The API key is sent to Google's Models API only after a validation confirmation, or to the selected generation endpoint after fresh per-task approval.
- Every Gemini generation task displays the exact payload, reason and destination and requires a fresh approval. The service enforces disabled state again immediately before dispatch. Disabling prevents future not-yet-dispatched requests; an already dispatched HTTP request cannot be recalled.
- A saved key is decrypted in app memory to make the approved request. Secure storage does not protect a compromised/rooted running device from all extraction risks.
- `INTERNET` is present only for the user-selected Gemini integration. No analytics or remote crash service is included.
- The app does not request `QUERY_ALL_PACKAGES`, `MANAGE_EXTERNAL_STORAGE`, `READ_CALL_LOG`, or `CALL_PHONE`.
- Accessibility must be manually enabled by the user in Android settings. It can read the visible accessible UI tree, so only enable it if that capability is wanted.
- No screen text, API key, model content or contact content is written to the runtime journal.

## Model pack import

The model manager copies user-selected files into the app-private support directory under `models/<role>/` and writes SHA-256 metadata. It does not download models, infer licenses, or mark them as verified. KWS imports are structurally validated against a five-file Zipformer2 pack and its SHA-256 manifest, but a successful import does not establish ONNX graph validity or runtime compatibility. Only the diagnostic KWS runtime exists. ASR, TTS and speaker verification remain blocked until each model-specific pipeline is implemented and tested.

## Third-party licensing

A preliminary direct dependency license inventory is provided in `THIRD_PARTY_NOTICES.md`. The final transitive dependency notices must be generated and reviewed after `flutter pub get` resolves the dependency graph. The declared local inference package currently has an unverified publisher on pub.dev and needs a source/supply-chain review before production distribution.

## Recovery

Read these files first:

- `BUILD_STATE.json` and `DECISIONS.md` (root mirrors)
- `.agent/STATE.md`
- `.agent/RESUME.md`
- `.agent/TASK_TRACKER.md`
- `.agent/WORKLOG.md`
- `.agent/TEST_REPORT.md`

The project uses Git and also stores human-readable recovery documents. Git is not a substitute for those files.


The Android project temporarily pins Flutter 3.50's AGP 9 compatibility properties (`android.builtInKotlin=false`, `android.newDsl=false`) because the app applies KGP and uses legacy Android DSL configuration. Do not remove them until all Android plugins are reviewed and an explicit built-in Kotlin/new DSL migration has passed compile and device tests.


## Current source checkpoint — M009/M010 source tooling

M008.1 remains the latest product-feature implementation: durable local reminder recovery. M009 adds a build-only Windows Flutter/Android pipeline and independent APK verification. M010 adds a read-only-by-default realme USB acceptance runner with explicit APK install/launch gates. M010.1 hardens the install boundary with device/API/native-ABI compatibility checks and sanitized native-command timeouts. Acceptance tooling is covered by 25 deterministic unit tests; see `documentation/MILESTONE_0101_PREINSTALL_COMPATIBILITY.md` and checkpoint 031.

These are source/tooling milestones only. The 156 Dart tests have NOT been executed, Pub has not generated a `pubspec.lock`, no APK exists, and no realme device has been tested. Flutter/Dart, Android SDK, Gradle, ADB and PowerShell were absent from the authoring environment.

## M009/M010 verification boundary

`tooling/verify_and_build.ps1` runs the actual Windows Flutter build pipeline and verifies the resulting APK's ZIP structure, application ID, SDK levels, signature, alignment and SHA-256. It deliberately does not use ADB or install the app. `tooling/acceptance_tools.py device` is separate and read-only by default. Only explicit `--install` and `--launch` flags may install/launch. The runner rejects emulator, network ADB, ambiguous and non-realme targets, omits the serial from persisted reports and does not make calls/send messages/emails/change settings/grant permissions.


M007.3 adds explicit service-level one-use consent to the Models API validation request, safe API-key normalization, model ID limits and streamed response byte/deadline ceilings. See `documentation/MILESTONE_0073_CLOUD_HTTP_BOUNDARY.md` and `.agent/checkpoints/checkpoint_025.md`. Total declared Dart tests: 145, NOT RUN.

M007.4 adds cancellable HTTP dispatch for Gemini Models API validation and generation, disables automatic redirects, and applies one deadline to request and response processing. See `documentation/MILESTONE_0074_CANCELLABLE_HTTP.md`. Total test declarations: 147, NOT RUN until a Flutter/Dart toolchain is available.


## M007.4 network boundary

Gemini Models API validation and generation use abortable HTTP requests with redirects disabled. A single deadline covers response headers and bounded streamed body processing. The 147 declared Dart tests have not been executed in this source-authoring environment. Windows Flutter/Pub/Dart/Android build and physical realme acceptance remain mandatory before runtime claims. See `documentation/MILESTONE_0074_CANCELLABLE_HTTP.md` and `.agent/checkpoints/checkpoint_026.md`.


M007.4 source archive acceptance has passed clean extraction and integrity verification (159 ZIP entries; 158/158 internal file hashes; source checker 153/153; packager tests 7/7). The 147 declared Dart tests remain NOT RUN, and Flutter/Android/device acceptance is still required.


## M008.1: durable local reminders

The reminder source now uses a bounded app-private native ledger, a boot receiver limited to restoring alarms, inexact idle-safe scheduling, SQLite-to-native reconciliation after process/force-stop loss and explicit terminal states (`fired`, `missed`, `cancelled`, `blocked`). Android notification-disabled delivery is not marked as fired. Alarm timing is inexact and can be deferred by OS power policy. See `documentation/MILESTONE_0081_REMINDER_RECOVERY.md`. The feature remains subject to an actual Android build and physical-device reboot/force-stop/Doze tests.


## M008.1 local reminder recovery

Reminders are stored in SQLite and mirrored into a bounded native Android ledger so AlarmManager receivers can operate without launching Flutter. Pending IDs use immutable explicit PendingIntents. A protected boot receiver restores reminders only; it never starts the microphone or assistant. Alarms use `setAndAllowWhileIdle`, not exact-alarm APIs, so timing is best-effort and may be delayed by Android idle/power policy. Boot recovery distinguishes reminders missed while the phone was off from ordinary overdue reminders. A read-only `Settings.Global.BOOT_COUNT` fallback detects reboot when the app was force-stopped and did not run its boot receiver. If the terminal outcome store is full during boot, a durable marker keeps classification pending until foreground synchronization frees capacity. Native terminal states are committed to SQLite before acknowledgement. Malformed/over-capacity ledgers fail closed; they are not silently truncated. See `documentation/MILESTONE_0081_REMINDER_RECOVERY.md`.


## Latest source checkpoint — M010.1

The latest source archive adds pre-install Android API/native ABI compatibility checks and sanitized command timeouts to the M010 acceptance runner. This remains source-tool verification only. The Windows Flutter build, Pub lockfile, 156 Dart tests, real APK verification and physical realme acceptance are still outstanding. Production voice commands remain disabled.

Source delivery for the latest checkpoint is `NORYX_MOBILE_FLUTTER_MILESTONE_0101_ACCEPTANCE_HARDENING.zip`; verify it with its detached SHA-256 sidecar.
