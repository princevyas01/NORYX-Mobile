# Research notes (checked 2026-12-19)

## Flutter / Android toolchain

- Flutter's Android documentation says the Flutter SDK and PATH configuration are required; installing an IDE plugin alone is insufficient: `https://docs.flutter.dev/platform-integration/android/setup`.
- Flutter 3.50 Android release notes identify AGP 9.1.1, Gradle 9.3.1 and Kotlin 2.4.10 as minimums, with a newer default template using AGP 9.3.1, Gradle 9.5.0 and Kotlin 2.4.20. This project pins the newer template trio, Java 17 bytecode target, compile SDK 36 and NDK r27. Actual compatibility must still be verified by Flutter/Gradle compilation. Source: `https://docs.flutter.dev/release/breaking-changes/android-gradle-plugin-9`.
- The project uses a checksum-pinned custom Gradle bootstrap because a standard Gradle wrapper JAR could not be generated in this environment. This is not the standard wrapper; the Windows/Unix launchers retrieve Gradle 9.5.0 and validate the archive SHA-256 before execution.

## Native Android constraints

- Microphone foreground services require microphone permission and the `microphone` foreground-service type, and while-in-use restrictions constrain background starts on modern Android. Therefore no boot-time/background microphone auto-start is assumed. Sources: `https://developer.android.com/develop/background-work/services/fgs/service-types`, `https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start`.
- An AccessibilityService is user-enabled from Android settings. The declaration uses `android:exported="true"` for system binding and `android.permission.BIND_ACCESSIBILITY_SERVICE` protection. The service is not automatically enabled. Source: `https://developer.android.com/reference/android/accessibilityservice/AccessibilityService`.
- Android `AlarmManager.setAndAllowWhileIdle` is not an exact-alarm guarantee; idle policy may delay/throttle delivery. Source: `https://developer.android.com/reference/android/app/AlarmManager`.
- Android Keystore provides cryptographic key protection boundaries, but cannot guarantee secrets remain inaccessible in a compromised runtime/device. Source: `https://developer.android.com/privacy-and-security/keystore`.

## AI / inference dependencies

- `llama_flutter_android` 0.2.6 describes GGUF loading and text generation APIs (`loadModel`, `generateChat`, `stop`, `dispose`), Android API 26+, Flutter 3.24+, Dart 3.3+ and NDK r27 requirements. Pub.dev marks the publisher as unverified; treat this dependency as a supply-chain risk and perform source review before production use. No package resolution, native build or handset inference test has been done. Source: `https://pub.dev/packages/llama_flutter_android`.
- `sherpa_onnx` 2.0.4 is pinned in `pubspec.yaml` for a KWS-only diagnostic adapter. Dart API docs show `KeywordSpotter`, `OnlineStream`, `acceptWaveform`, `isReady`, `decode`, `getResult`, `reset`, and explicit `free()`. The native package publisher is marked unverified; artifact provenance, Pub resolution, Android build and physical-device detection are still unverified. Source: https://pub.dev/packages/sherpa_onnx and https://pub.dev/documentation/sherpa_onnx/latest/sherpa_onnx/KeywordSpotter-class.html.
- Actual KWS/ASR/speaker/TTS model selection is deferred until the physical handset ABI, RAM, thermal profile and latency are measured. No models are bundled.

## Gemini

- Gemini REST uses the `x-goog-api-key` header and `generateContent` endpoint. Model identifiers and availability can change. NORYX therefore queries the Models API only after the user explicitly taps Validate and requires a user-selected returned model before generation. No model ID is hard-coded. Source: `https://ai.google.dev/gemini-api/docs`.
- A stored Gemini key is not consent. The generation path requires fresh task-scoped approval and shows the exact text to be sent. Key validation has a separate dialog because the key is transmitted to the Google Models API even though task text is not sent.

## Package and license review

- The direct package constraints in `pubspec.yaml` were checked against package metadata, including `sqflite 2.4.8`, `flutter_secure_storage 11.2.0`, `permission_handler 13.1.1`, `llama_flutter_android 0.2.6`, `http 1.6.0`, `path 1.9.1`, `crypto 3.0.7`, `file_picker 10.3.10` and `path_provider 2.1.5`.
- Android `flutter_secure_storage` documents encrypted storage backed by RSA-OAEP and AES-GCM in its Android implementation. This is an at-rest control, not a defense against a rooted/compromised running device. Source: `https://pub.dev/packages/flutter_secure_storage`.
- The exact transitive graph and generated notices must be checked after `flutter pub get`; no `pubspec.lock` is available yet. A preliminary direct dependency review is in `THIRD_PARTY_NOTICES.md`.

## Important caveat

These research findings informed source structure and conservative defaults. They do not substitute for `flutter pub get`, compilation, device benchmarks, model testing or security review. The complete source URLs above are recorded for future verification.

## Milestones 003-004: build and handset prerequisites (checked 2026-12-19)

- Flutter 3.50.1 is the minimum SDK baseline. The official Flutter 3.50 migration guide states that 3.50.0 had three Android build regressions and recommends Flutter 3.50.1 or later. It also sets Flutter 3.50 Android minimums at AGP 9.1.1, Gradle 9.3.1, KGP 2.4.10 and JDK 17; the 3.50 template defaults are AGP 9.3.1, Gradle 9.5.0 and KGP 2.4.20. The current project pins the template defaults. Sources: https://docs.flutter.dev/release/breaking-changes/flutter-gradle-plugin-variant-api and https://docs.flutter.dev/release/breaking-changes/android-build-tool-minimum-versions.
- Flutter 3.50 was announced on 2026-11-11 with Dart 3.14. Source: https://flutter.dev/blog/whats-new-in-flutter-3-50.
- Flutter's Android setup guide (Windows tab) specifies Android SDK Platform 36, Platform-Tools, Command-line Tools, Build-Tools, NDK and Android SDK license acceptance. Physical-device setup requires USB debugging and acceptance of the debugging prompt. Source: https://docs.flutter.dev/platform-integration/android/setup.
- Android documents that `adb` is supplied by Android SDK Platform-Tools and that `adb devices` lists devices; connected phones must have USB debugging enabled and accept the RSA authorization prompt. `-s` targets an exact serial when multiple devices are present. Sources: https://developer.android.com/tools/adb and https://developer.android.com/studio/run/device.
- `llama_flutter_android 0.2.6` is listed on pub.dev as Android-only, API 26+, NDK r27+, ARM64 optimized, and MIT licensed. Its publisher is marked unverified. Its README documents Vulkan GPU support and a GPU detection API; this does not demonstrate that a particular realme firmware has a working Vulkan delegate. Sources: https://pub.dev/packages/llama_flutter_android, https://pub.dev/packages/llama_flutter_android/license, and https://pub.dev/packages/llama_flutter_android/versions.
- Pub.dev package metadata checked for `sqflite 2.4.8` (Dart 3.12 minimum), `flutter_secure_storage 11.2.0` (Dart 3.8 minimum), `permission_handler 13.1.1` (Dart 3.12 minimum), and `file_picker 10.3.10` (includes an Android Tika vulnerability fix). These metadata checks do not replace solving the actual transitive dependency graph. Sources: https://pub.dev/packages/sqflite, https://pub.dev/packages/flutter_secure_storage, https://pub.dev/packages/permission_handler, and https://pub.dev/packages/file_picker/changelog.
- Device discovery uses Android `getprop`, `/proc/meminfo`, `/proc/cpuinfo`, `df`, `dumpsys battery`, `dumpsys thermalservice`, `dumpsys hardware_properties`, `dumpsys SurfaceFlinger`, Android system feature flags and CPU sysfs. OEM firmware may suppress some values. This script gathers observations only; it does not infer runtime NNAPI/Vulkan suitability or sustained thermal performance.

## Execution environment evidence

- `java -version`: OpenJDK 21.0.12.
- `python3 --version`: Python 3.13.5.
- `flutter`, `dart`, `adb`, `sdkmanager`, `gradle`, `powershell` and `pwsh`: not found on PATH.
- `curl -IL` requests to `storage.googleapis.com`, `dl.google.com` and `repo.maven.apache.org` failed with DNS resolution errors. No SDK bootstrap was attempted again after confirming the environment cannot resolve these distribution hosts.


## Additional audit findings from the slower Milestone 003-004 review (2026-12-19)

- Flutter 3.50's template defaults are AGP 9.3.1, Gradle 9.5.0 and KGP 2.4.20. The actual project pins match. Kotlin's compatibility table lists KGP 2.4.20-2.4.21 as fully supported with AGP through 9.3.1 and Gradle through 9.7.0. Sources: https://docs.flutter.dev/release/breaking-changes/android-build-tool-minimum-versions, https://kotlinlang.org/docs/gradle-configure-project.html.
- The Gradle 9.5.0 binary distribution SHA-256 used by the custom bootstrap (`553c78f50dafcd54d65b9a444649057857469edf836431389695608536d6b746`) matches Gradle's published release checksum. Source: https://gradle.org/release-checksums/.
- `llama_flutter_android 0.2.6` documents Android API 26+, NDK r27+, ARM64 optimization, Vulkan GPU support and a GPU capability query. Pub.dev currently marks its publisher unverified. This package remains a build/runtime supply-chain and compatibility gate. Source: https://pub.dev/packages/llama_flutter_android.
- Android NNAPI's NDK API was deprecated in Android 15. The physical discovery script records feature/service names as evidence only; they must not be used to assume that an NNAPI execution provider exists or is a suitable accelerator. Sources: https://developer.android.com/ndk/guides/neuralnetworks/, https://developer.android.com/ndk/guides/neuralnetworks/migration-guide.
- Google Play new apps and updates have required target API 36 or higher since 2026-08-31. NORYX currently targets API 35 intentionally for the first direct-APK device-validation loop; the README and build docs flag API 36 migration as a release gate, not as current Play readiness. Source: https://developer.android.com/google/play/requirements/target-sdk.
- Android 14+ microphone foreground services require the microphone service type and `FOREGROUND_SERVICE_MICROPHONE`, require `RECORD_AUDIO`, and are constrained by while-in-use rules. The future NORYX armed-state service must be started while a visible activity is in the foreground and must not rely on boot-time/background start. Sources: https://developer.android.com/develop/background-work/services/fgs/service-types, https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start.

- Additional AGP 9 migration detail: Flutter 3.50 documents that AGP 9 enables built-in Kotlin and the new Android DSL by default, while Flutter's compatibility bridge writes `android.builtInKotlin=false` and `android.newDsl=false` for legacy app/plugin projects. Flutter also states that direct Gradle invocations do not automatically add these properties. NORYX now checks them into `android/gradle.properties`; the project still applies KGP 2.4.20, which Flutter marks as deprecated on AGP 9. Migrate only after every Android plugin's compatibility is verified. Source: https://docs.flutter.dev/release/breaking-changes/android-build-tool-minimum-versions.
- Optional `dumpsys battery` and `dumpsys thermalservice` captures in the build/install script are treated as diagnostics, not build prerequisites. This prevents an OEM-specific diagnostic service failure from being reported as an APK build failure.


## Milestone 005: GGUF and local runtime review (2026-12-19)

- The official GGUF specification defines the header fields used by the inspector: architecture, general model identity, dominant file type, layer count, context length, attention heads and optional K/V dimensions. `general.file_type` is the dominant tensor type and must not be presented as a per-tensor quantization audit. Source: https://github.com/ggml-org/ggml/blob/master/docs/gguf.md.
- Android `ActivityManager.MemoryInfo` exposes `totalMem`, `availMem`, `lowMemory` and `threshold`. The Kotlin bridge now forwards these values directly for policy checks; Android virtual memory/marketing RAM expansion is not treated as physical RAM. Source: https://developer.android.com/reference/android/app/ActivityManager.MemoryInfo.
- Rechecked the current `llama_flutter_android 0.2.6` changelog on 2026-12-19. It explicitly states that the Vulkan backend (`GGML_VULKAN`) is compiled into the native `.so`, adds `detectGpu()`, and fixes reported use-after-free on dispose/engine detach during generation plus stream terminal-event/token-ordering defects. The earlier 0.2.3 changelog entry disabled Vulkan; 0.2.6 is the later re-enable claim. Pub.dev still marks the uploader unverified. Therefore the package's claim is now documented accurately, but NORYX keeps GPU layers at zero until the exact resolved archive and ABI-specific `.so` are independently inspected and the handset is benchmarked. Sources: https://pub.dev/packages/llama_flutter_android/changelog, https://pub.dev/packages/llama_flutter_android, https://pub.dev/documentation/llama_flutter_android/latest/.
- `llamadart 0.32.0` was a candidate at research time. It offers a broader runtime/backend set, but was newly published only hours before the review and uses build hooks to fetch native binaries. Replacing the inference plugin before a reproducible first Flutter/Android build would combine too many unknowns. Reassess after baseline build/device evidence. Source: https://pub.dev/packages/llamadart.
- The admission formula is a conservative local policy, not a published Android or llama.cpp guarantee. The 1.2x file-size factor, 384 MiB overhead and system reserve are chosen as refusal heuristics. They must be calibrated against actual cold-load/peak-memory/thermal measurements.
- GPU property strings, Vulkan system properties and Android feature names are diagnostic clues only; the current llama.cpp binary and its delegate/backend must be proven in a benchmark. NNAPI's NDK interface deprecation also means device feature flags do not establish a suitable NNAPI provider. Source: https://developer.android.com/ndk/guides/neuralnetworks/.

## Milestone 005 environment and validation evidence

- `python3 tooling/verify_workspace.py`: 63/63 structural assertions passed in the latest review. Earlier lower counts in dated worklog entries reflect earlier checker revisions. The check inspects source wiring and policy markers; it is not a Dart analyzer/compiler and does not execute Kotlin or native code.
- Android XML: 7 files parsed; project JSON: 2 files parsed; 63 relative Dart import paths resolved; `sh -n android/gradlew`, Gradle checksum reference check and `git diff --check` passed.
- 54 Dart regression cases are declared across `test/local_runtime_test.dart` and `test/noryx_state_test.dart`, but `flutter test` was not run because Flutter/Dart are not installed. Pub resolution and `pubspec.lock` generation are also pending.
- Native package artifact inspection, APK build, ADB install, physical phone report, model loading, token generation, memory/thermal/battery benchmarks and Vulkan audit are all NOT RUN.


- Android process-bitness verification: `android.os.Process.is64Bit()` is a public API added at API 23 and reports whether the current process is a 64-bit runtime. NORYX has minSdk 26, so the native bridge can require a real 64-bit app process in addition to seeing `arm64-v8a` in `Build.SUPPORTED_ABIS`. Source: https://developer.android.com/reference/android/os/Process#is64Bit().

- GGUF dominant file-type mapping rechecked against `ggml-org/ggml/docs/gguf.md`: `general.file_type` values 0-18 map through `MOSTLY_Q6_K`; this is not the same enum as per-tensor `ggml_type`. The inspector's displayed labels follow the general file type mapping. The metadata parser is little-endian only; the current spec discusses a possible big-endian form, which is not supported here. Sources: https://github.com/ggml-org/ggml/blob/master/docs/gguf.md, https://github.com/ggml-org/llama.cpp/blob/master/ggml/include/gguf.h.
- Added a source regression case for all documented dominant `general.file_type` enum values 0-18 and an unknown future value. This increases the declared Dart test count to 54 (42 local runtime + 12 existing); none were executed in this SDK-less container.


- Android memory API precision check (2026-12-19): `ActivityManager.MemoryInfo.totalMem` is documented as the amount of memory accessible to the kernel; it is approximate system RAM and excludes fixed below-kernel allocations. `availMem` is the current available system memory and `threshold` is the low-memory boundary used by the system. The app uses those four values only; it does not use `advertisedMem` or OEM virtual-RAM expansion. The Model Manager label was corrected to `System RAM (kernel accessible)`. Source: https://developer.android.com/reference/android/app/ActivityManager.MemoryInfo.


## Milestone 006 — sherpa KWS and Android microphone foreground service (2026-12-20)

### sherpa-onnx

- `sherpa_onnx` package 2.0.4 lists Android ARM32/ARM64 support and supports offline KWS/ASR/TTS/speaker features at the native library level. NORYX currently wires KWS only; package capabilities are not proof that the remaining pipelines exist in this app. Pub.dev marks the uploader unverified; inspect the exact resolved package archive and packaged ABI libraries after `flutter pub get`.
- The upstream Dart Zipformer KWS streaming example uses `acceptWaveform`, `isReady`, `decode`, `getResult` and `reset`. The code now checks the result immediately after each decode, inside the readiness loop, and resets the stream on detection.
- Keyword files are tokenized with the selected model vocabulary. The upstream docs describe tokenization and score/threshold/label markers; raw `HEY NORYX` text is not a valid universal KWS keyword entry. Tokenizer kind and exact `text2token` CLI arguments depend on the model package.
- The upstream model listing uses Zipformer2 KWS filename variants with chunk-8 and chunk-16 names; those model-specific variants must not be mixed. Published example latency figures are not NORYX benchmarks.

Sources inspected:
- sherpa-onnx 2.0.4 package/platform metadata: https://pub.dev/packages/sherpa_onnx/versions/2.0.4
- KWS Dart API/configuration: https://k2-fsa.github.io/sherpa/onnx/streaming/keyword-spotting/index.html
- Official Dart Zipformer KWS example: https://github.com/k2-fsa/sherpa-onnx/blob/master/dart-api-examples/keyword-spotter/bin/zipformer-transducer.dart
- Keyword tokenization docs: https://github.com/k2-fsa/sherpa/blob/master/docs/source/onnx/kws/index.rst
- Pretrained KWS model list: https://github.com/k2-fsa/sherpa/blob/master/docs/source/onnx/kws/pretrained_models/index.rst

### Android microphone foreground service

- Android 14+ microphone foreground services require declared microphone FGS type and permissions, plus RECORD_AUDIO; background-start restrictions mean NORYX starts only from a visible/resumed activity.
- Android 13+ notification permission is not required solely for an FGS to launch. When notification permission is denied, the service still appears in system active-app/Task Manager UI but is omitted from the normal notification drawer. NORYX chooses a stricter policy by refusing microphone arming without this permission so the owner sees a drawer notification and Stop control.
- Android microphone privacy indicators remain an OS-level cue while recording. Foreground notification and Stop action are complementary to the privacy indicator.

Sources inspected:
- FGS type requirements: https://developer.android.com/about/versions/14/changes/fgs-types-required
- FGS background start limits: https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start
- Notification runtime permission behavior: https://developer.android.com/develop/ui/views/notifications/notification-permission

### Evidence boundary

Documentation/API source confirms API shape and platform rules, not the actual installed artifact. Pub resolution, native library inspection, Dart tests, Gradle compilation and target-phone tests remain outstanding. No model weights are bundled or endorsed.


## 2026-12-20 — M006 Android audio lifecycle source review

- Android's AudioRecord reference documents that `getMinBufferSize()` returns a minimum required buffer, not a guarantee of smooth recording under load; a larger polling buffer is appropriate for this streaming reader. Source: https://developer.android.com/reference/android/media/AudioRecord
- Android 14 requires foreground-service type declarations and the matching microphone FGS permission; microphone access is subject to while-in-use restrictions and the service must be started while a visible activity is in an eligible state. Sources: https://developer.android.com/about/versions/14/changes/fgs-types-required and https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start
- Pub.dev lists sherpa_onnx 2.0.4 as supporting offline KWS, ASR, TTS, speaker verification and VAD; its Flutter platform matrix lists Android ARM32/ARM64. This package feature list does not prove the selected KWS model pack, native ABI artifacts or this handset's runtime. Source: https://pub.dev/packages/sherpa_onnx/versions/2.0.4


## 2026-12-20 — Additional Android lifecycle references for M006

- Android's current microphone foreground-service documentation states that microphone FGS use requires the `microphone` service type and `FOREGROUND_SERVICE_MICROPHONE` permission plus `RECORD_AUDIO`; microphone runtime permission remains subject to while-in-use/background start restrictions. NORYX starts only from a resumed, visible Activity and intentionally requires its own notification visibility policy. Primary source: https://developer.android.com/develop/background-work/services/fgs/service-types
- Android's foreground-service launch guide documents that an FGS is launched with `startForegroundService()` and promoted by the service, and that target Android versions apply background-start and service-type permission checks. Primary source: https://developer.android.com/develop/background-work/services/fgs/launch
- Upstream sherpa-onnx Android KWS samples and Kotlin API show the `KeywordSpotter`/model configuration surface. These references do not validate NORYX's resolved Flutter plugin archive, model license, exact ONNX graph or handset detection performance. Primary sources: https://github.com/k2-fsa/sherpa-onnx/tree/master/android/SherpaOnnxKws and https://github.com/k2-fsa/sherpa-onnx/blob/master/sherpa-onnx/kotlin-api/KeywordSpotter.kt


## 2026-12-20 — M007 Action Security research basis

- Android `Intent.ACTION_DIAL` opens the dialer with a telephone number and leaves the final call action to the user; Android's documentation recommends it for ordinary dialing flows. `ACTION_CALL` initiates the call directly and requires `CALL_PHONE`, so NORYX deliberately retains `ACTION_DIAL` only. Primary references: https://developer.android.com/reference/android/content/Intent#ACTION_DIAL, https://developer.android.com/reference/android/content/Intent#ACTION_CALL, https://developer.android.com/reference/android/Manifest.permission#CALL_PHONE.
- Dart documents `Random.secure()` as an operating-system-backed cryptographically secure random source and may throw `UnsupportedError` if a secure source is unavailable. Challenge creation therefore fails rather than downgrading to a weak source. Primary reference: https://api.dart.dev/dart-math/Random/Random.secure.html.
- Flutter `RouteObserver`/`RouteAware` provides route lifecycle notification, including `didPushNext` when a route is covered. NORYX uses this to request KWS diagnostic shutdown when the Security Centre route is obscured, in addition to app lifecycle shutdown. Primary references: https://api.flutter.dev/flutter/widgets/RouteObserver-class.html, https://api.flutter.dev/flutter/widgets/RouteAware/didPushNext.html.
- M007 implementation is not yet compiled or runtime tested. API documentation establishes contract semantics only; device acceptance remains required.


- Follow-up review found that `RouteObserver<PageRoute>` would not notify the Security Centre when a non-`PageRoute` popup (for example, a dialog route) obscured it. The observer is now `RouteObserver<Route<dynamic>>`, while Security Centre subscribes to its current `ModalRoute`, so route coverage includes page and popup/dialog route types. Flutter's RouteObserver docs explicitly recommend `RouteObserver<Route>` when all route types should be observed. Primary reference: https://api.flutter.dev/flutter/widgets/RouteObserver-class.html.


## 2026-12-20 — Gemini REST authentication and streamed HTTP

- Google Gemini API Generate Content REST documentation confirms API key authentication through the `x-goog-api-key` header and the `generateContent` endpoint format: https://ai.google.dev/api/generate-content
- Dart package:http `Client` API documents `Client.send` as the low-level request/stream response entry point: https://pub.dev/documentation/http/latest/http/Client-class.html
- `StreamedResponse` documents the streamed response abstraction: https://pub.dev/documentation/http/latest/http/StreamedResponse-class.html
- Applied without adding dependencies: service-level fresh validation consent, safe API key header normalization, model path bounds and bounded response streaming.

## M007.4 — HTTP cancellation and redirect policy (2026-12-20)

- The project pins `package:http: ^1.6.0`. The official `http` 1.6.0 `AbortableRequest` API exposes `abortTrigger`; `IOClient` and other documented clients support aborting before response headers or while consuming the response stream. Use the public high-level `AbortableRequest` API rather than depending on `dart:io` internals. Sources: https://pub.dev/documentation/http/latest/http/AbortableRequest-class.html (the class page explicitly identifies its API version as http 1.6.0); https://pub.dev/documentation/http/latest/ (Aborting requests section, supported clients and lifecycle).
- The default `dart:io` redirect policy is true. The Gemini boundary now sets `followRedirects = false` on each `AbortableRequest`; redirects are surfaced as 3xx failures and are not followed. Source: https://api.flutter.dev/flutter/dart-io/HttpClientRequest/followRedirects.html.
- M007.4 uses a single timer/deadline across request dispatch and response body consumption. The native default IOClient supports the abort trigger. An injected third-party client may not support actual cancellation, so the Future timeout remains a bounded logical timeout and tests verify trigger completion rather than pretending every custom client guarantees socket cancellation.
- No dependencies were added or upgraded.


## 2026-12-20 — Android AlarmManager and reboot recovery research (M008.1)

- Android's official alarm guide recommends inexact alarms for user-specified actions after a time when exact timing is unnecessary; it specifically identifies `setAndAllowWhileIdle()` for alarms that may execute while idle. Delivery may be delayed by power-saving policy, so NORYX must not market this as exact. <https://developer.android.com/develop/background-work/services/alarms>
- Android documents that alarm registrations are cleared at shutdown and describes `RECEIVE_BOOT_COMPLETED` plus `ACTION_BOOT_COMPLETED` as the restoration pattern, conditional on the app having been launched by the user at least once. <https://developer.android.com/develop/background-work/services/alarms>
- `ACTION_BOOT_COMPLETED` is protected and the app must hold `RECEIVE_BOOT_COMPLETED`; boot receiver registration is limited to this action. <https://developer.android.com/reference/android/content/Intent#ACTION_BOOT_COMPLETED> <https://developer.android.com/reference/android/Manifest.permission#RECEIVE_BOOT_COMPLETED>
- The Android API documentation advises considering `setAndAllowWhileIdle()` rather than `setExactAndAllowWhileIdle()` when the user does not require precise alarm timing, because exact alarms have a power cost. <https://developer.android.com/reference/android/app/AlarmManager#setAndAllowWhileIdle(int,long,android.app.PendingIntent)>


## M008.1 Android AlarmManager and boot recovery references

- Android `AlarmManager.setAndAllowWhileIdle()` is specifically intended for user-specified events that may need delivery during idle, but it is not an exact alarm and remains subject to platform rate/power restrictions. Source: https://developer.android.com/reference/android/app/AlarmManager.html and https://developer.android.com/develop/background-work/services/alarms.
- Android documents `ACTION_BOOT_COMPLETED` as a system broadcast usable for app initialization such as installing alarms; apps must hold `RECEIVE_BOOT_COMPLETED`. Source: https://developer.android.com/reference/android/content/Intent#ACTION_BOOT_COMPLETED.
- The app intentionally does not request exact-alarm privilege. Reminder times are therefore best-effort and the UI/docs must not describe them as guaranteed at an exact minute.

- `Settings.Global.BOOT_COUNT` is documented as an integer boot counter, added in API 24. NORYX reads it with the default-value overload; if unavailable it returns an unknown sentinel and boot-broadcast recovery remains the fallback. Source: https://developer.android.com/reference/android/provider/Settings.Global#BOOT_COUNT.


## M009/M010 — toolchain and artifact research (2026-12-20)

- Flutter 3.50 was released on 2026-11-11. Flutter's official 3.50 announcement gives the new-project Android toolchain defaults as AGP 9.3.1, Gradle 9.5.0, Kotlin Gradle Plugin 2.4.20 and Java 17. This matches the accepted source baseline, so the pins were preserved rather than changed speculatively: https://flutter.dev/blog/whats-new-in-flutter-3-50 and https://docs.flutter.dev/release/whats-new.
- Flutter's official minimum-version migration guidance states Flutter 3.50 minimums AGP 9.1.1, Gradle 9.3.1 and KGP 2.4.10, recommends template defaults 9.3.1/9.5.0/2.4.20 to clear warnings, and calls out fixes in Flutter 3.50.1 for regressions introduced in 3.50.0: https://docs.flutter.dev/release/breaking-changes/android-build-tool-minimum-versions and https://docs.flutter.dev/release/breaking-changes/flutter-gradle-plugin-variant-api.
- Android official documentation describes `apksigner` for APK signature verification and the SDK Build Tools command line. The Android tools page identifies `aapt2`, `apksigner`, `zipalign` and `adb` as distinct functions; M009 uses `aapt` for manifest/package badging, `apksigner` for signature validation and `zipalign -c` for alignment. https://developer.android.com/tools/apksigner, https://developer.android.com/tools/releases/build-tools and https://developer.android.com/tools.
- These sources justify the source-level pin and verifier design. They do not show that this project's exact transitive plugin graph or native Android modules build; `flutter pub get`, analyzer, tests and Gradle build remain the authority.


## 2026-12-20 — M010.1 APK/device pre-install compatibility research

- Android documents `android:minSdkVersion` as the minimum API level required by the app and states the system prevents installation when the device API level is below it: https://developer.android.com/guide/topics/manifest/uses-sdk-element
- Android's `Build.SUPPORTED_ABIS` is an ordered list of ABIs supported by the device: https://developer.android.com/reference/android/os/Build#SUPPORTED_ABIS
- Android NDK ABI documentation describes APK native libraries under ABI-specific `lib/<abi>/` directories and package-manager ABI selection during installation: https://developer.android.com/ndk/guides/abis
- The CLI's extra check is preflight-only; Android Package Manager remains authoritative. It is deliberately fail-closed if native APK ABI evidence is unavailable.
