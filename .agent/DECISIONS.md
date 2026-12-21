# Architecture and product decisions

1. **Fresh workspace, no destructive recovery.** The earlier ZIPs described in the handoff were not attached and were not found in Library search/listing. A new source foundation was created; no claim is made that it is a patch of the old scaffold.
2. **Offline-first routing.** Deterministic native commands precede model reasoning. Cloud inference is a separate explicit action and never an automatic fallback.
3. **Gemini key storage is not consent.** The API key is stored via secure storage. Every generation request needs a new task-scoped grant containing the exact payload, reason, approval timestamp and unique task ID.
4. **API-key validation is separately consented.** Tapping Validate opens a dialog describing that the API key will be sent in an HTTPS header to Google's Models API. It does not submit task content.
5. **No direct calls.** Call requests resolve contacts, require explicit in-app confirmation and pass the number to Android `ACTION_DIAL`. The app does not request `CALL_PHONE`.
6. **No `QUERY_ALL_PACKAGES`.** App launch uses a finite package allowlist and declared package queries. Arbitrary app discovery is not promised.
7. **Accessibility is optional and user-enabled.** The service reads visible accessibility text and skips nodes marked as password fields. It is exported for system binding and protected by `BIND_ACCESSIBILITY_SERVICE`.
8. **Voice remains unavailable until genuine runtime wiring exists.** KWS, owner speaker verification, ASR and TTS are not operational. The current service fails closed and never captures microphone audio.
9. **Model import does not mean runtime compatibility.** SHA-256 manifests detect file changes. Model architecture, tokenizer, configuration, license, RAM and runtime compatibility must be independently verified.
10. **Reminder timing is inexact.** The first milestone uses `AlarmManager.setAndAllowWhileIdle` without exact-alarm access. Doze/OEM policies can delay it; reboot restoration is not implemented.
11. **Physical model sizing is deferred.** The real device must be inspected for ABI, RAM, storage, API and thermal behavior before choosing local model sizes.
12. **No production claim for an unverified inference plugin.** The declared `llama_flutter_android` package publisher is unverified on pub.dev; review exact source and transitive native artifacts before production use.
13. **Do not store voiceprint data yet.** Secure Gemini key storage is implemented; voice enrollment, speaker profile encryption and biometric material storage are not. No placeholder voiceprint is created.

14. **Separate Gemini enablement from key storage.** A key can exist in secure storage while the integration remains disabled. Missing/false enablement state blocks both API validation and generation inside `GeminiService`, not only in the UI. Key removal disables first. This is a defense-in-depth app policy, not a network firewall against modified application code.
15. **Recheck cloud gate at dispatch.** Re-read the enabled flag after async key/model/journal work and immediately before the HTTP request. A request already dispatched cannot be recalled; disabling affects requests not yet dispatched.
16. **Inject Gemini credentials for deterministic policy tests.** `GeminiCredentialStore` isolates the service from the Android secure-storage plugin; tests use an in-memory fake and `MockClient`. Test code is present but awaits execution on a Flutter toolchain.
17. **Treat model import as a transaction.** Use a validated leaf name, collision-safe `.part` staging, SHA-256 calculation, final rename and manifest commit. Remove staged/copied files if import fails. The manifest explicitly marks assets `imported_not_runtime_verified`; file integrity is not model/runtime compatibility.

18. **Validate stored Gemini model IDs at use time.** Model IDs are validated when selected and again before URL construction during generation. Secure-storage corruption must not turn a stored preference into an arbitrary endpoint path.
19. **Consume consent grants before asynchronous work.** A grant task ID is marked used before the first `await`, preventing concurrent or retried invocations from racing through the check.

## Milestone 003-004 decisions

- Raise the Flutter constraint from `>=3.50.0` to `>=3.50.1` and Dart minimum from `>=3.12.0` to `>=3.14.0`. The current Flutter 3.50 Android migration guide recommends 3.50.1 or later because 3.50.0 has documented Android build regressions; Flutter 3.50 ships Dart 3.14. This intentionally avoids creating a build baseline around a known regressed patch.
- Keep AGP 9.3.1, Gradle 9.5.0, KGP 2.4.20, JDK 17 bytecode target, compile SDK 36 and NDK 27. These are aligned with Flutter 3.50 template defaults/minimum requirements; changing them without an actual compatibility failure would introduce needless churn.
- Add a Windows build-environment preflight script and separate physical-device discovery script. The first only inventories toolchain readiness; the second performs read-only ADB queries and never installs the app or runs a stress test.
- Device discovery must reject emulator and obvious network-ADB targets, and must not persist the ADB serial. The report distinguishes hardware metadata snapshots from actual accelerator suitability and sustained thermal benchmarks.
- Do not create `pubspec.lock` by hand. The Pub solver must generate it on a supported Windows development machine; then commit it and regenerate the transitive license inventory.
- Do not choose model sizes, KWS/ASR models, speaker embedding model or TTS model until the physical handset report is collected and reviewed.


20. **Target API split:** compile SDK 36, min SDK 26, target SDK 35 for the initial direct-sideload test. API 36 target migration is a pre-Google-Play release gate and requires Android 16 target-behavior tests; do not conflate `compileSdk` with `targetSdk`.
21. **Toolchain preflight is fail-fast:** only Flutter stable >=3.50.1 is accepted; the preflight checks the JDK reported by `flutter doctor`, rather than trusting only the shell's `java`, and requires API 36, Build-Tools 36.0.0, platform tools, command-line tools and the pinned NDK.
22. **Pub lockfile provenance:** `pubspec.lock` must be produced by `flutter pub get`; the build script now stops if the solver reports success but the lockfile is missing. Never hand-author a dependency lockfile.
23. **Device identity is transport-aware:** Milestone 004 requires an authorized USB transport, not wireless ADB or an emulator. Realme identity may be established by manufacturer, brand or an `RMX` model prefix, since vendor properties vary.
24. **Accelerator discovery is not benchmarking:** GPU/NNAPI feature flags and system properties are only hints. NNAPI's NDK API is deprecated from Android 15; do not treat its presence as a selected inference backend. Test actual Vulkan/runtime/model behavior on the handset.

25. **Make the AGP 9 compatibility bridge explicit:** NORYX still applies KGP and uses legacy Android DSL configuration. Set `android.builtInKotlin=false` and `android.newDsl=false` in `android/gradle.properties` because Flutter notes that direct Gradle invocations do not receive automatic compatibility-property injection. KGP application is deprecated on AGP 9; do not migrate until every resolved Android plugin and both debug/release builds have been verified.
26. **Device telemetry is non-blocking:** battery and thermal `dumpsys` captures are optional. They must not turn a successfully compiled APK into a failed build/install workflow on firmware that omits a diagnostic service. The separate Milestone 004 report records optional capture failures.


## Milestone 005: local runtime decisions

27. **Inspect metadata before native load.** GGUF v2/v3 parsing is bounded to a 64 MiB header and explicit key/string/array/count limits. It reads only metadata and does not validate tensor descriptors/payloads. The native loader is the complete-format authority.
28. **Display author/license metadata as unverified.** Model files can self-declare repository/license fields. SHA-256 compares the file with the local import manifest; it cannot prove source identity or rights.
29. **Fail closed on unknown Android resource telemetry.** Pre-load and live inference guards require plausible Android-reported kernel-accessible system RAM, available memory and low-memory threshold values, supported arm64 ABI and acceptable thermal state.
30. **Use conservative single-sequence F16 KV estimates.** Admission computes weight-file heuristic + F16 K/V estimate + 384 MiB overhead, preserving the largest of 1.25 GiB, 20% Android-reported kernel-accessible system RAM and Android's threshold. These are planning constants, not empirical allocation guarantees.
31. **Force CPU-only inference in this milestone.** `llama_flutter_android 0.2.6` changelog states that `GGML_VULKAN` is compiled into its native `.so` and that `detectGpu()` is provided. This is not an independent audit of the resolved package archive/native libraries or proof of stable/performance-positive Vulkan on the target handset; pub.dev marks the uploader unverified. Keep `gpuLayers=0` pending artifact/ABI inspection and physical-device correctness, memory, throughput, thermal and battery benchmarks.
32. **Load only for explicit local reasoning.** Selecting a model only stores its path and displays inspected metadata; it does not create a native controller. Chat routes deterministic actions first, and only then attempts selected local text reasoning.
33. **Keep LLM text-only.** The prompt explicitly states that no device-control tools are exposed and forbids claiming actions. Action execution remains inside the deterministic router and its confirmation gates.
34. **Dispose after each generation.** Models are unloaded on success, error, timeout, cancellation, app backgrounding and memory pressure. This prioritizes predictable memory ownership over latency; measure cold-load overhead on the actual handset.
35. **Do not fake native cancellation.** A timed-out Dart Future does not cancel the underlying plugin load. Retain controller ownership until the original future settles, block additional native model controllers and require force-close/reopen if it remains unresolved for ten minutes.
36. **No hardware claims before hardware tests.** Physical model size, GPU backend, tokens/sec, peak RAM, thermal behavior and battery drain remain unknown until a realme handset report and test session exist.

37. **Require the actual process to be 64-bit.** `Build.SUPPORTED_ABIS` describes device-supported ABIs, not the bitness of the already-running app process. Because the declared Android plugin documents ARM64 optimization, but the resolved artifact is not yet audited, the native bridge reports `android.os.Process.is64Bit()` and admission refuses a 32-bit process even when the handset also advertises `arm64-v8a`. This API is available from API 23; project minSdk is 26.

38. **Treat the GGUF inspector as little-endian only.** The current GGUF specification describes little-endian as the default and also discusses big-endian files; this parser reads little-endian and rejects unsupported version/count interpretations rather than attempting byte-order heuristics. Big-endian fixtures are outside this milestone.

39. **Size models from kernel-visible memory, not virtual expansion.** The Kotlin bridge uses `ActivityManager.MemoryInfo.totalMem`, `availMem`, `lowMemory` and `threshold`. `totalMem` is system memory accessible to the kernel, not a retail marketing capacity or OEM virtual-RAM expansion number. Model admission does not use `advertisedMem` or vendor expansion features; UI wording says `System RAM (kernel accessible)`.


## M006-D01 — Production voice remains fail-closed

A wake-word hit is not owner authentication. M006 is only a user-tapped KWS diagnostic and must stop at the phrase. Keep `VoiceAuthService.isOperational == false` until enrollment, local speaker embeddings, calibrated thresholds, replay mitigations and negative tests are implemented. Do not capture the following command or route actions from this diagnostic.

## M006-D02 — Require POST_NOTIFICATIONS as an app-level visibility policy

Android 13+ does not require `POST_NOTIFICATIONS` solely to launch a foreground service. NORYX nevertheless requires it before microphone capture because the product policy requires an ongoing notification with a visible Stop action. UI and documentation must state this is stricter than the platform minimum, not an Android technical requirement.

## M006-D03 — Fail closed on stream discontinuity and bounded-queue overload

A streaming decoder must not receive dropped or reordered PCM. Keep the EventChannel queue at eight events and KWS worker queue at four outstanding frames. A sequence gap, missing/invalid acknowledgement or overflow stops capture instead of silently allowing audio discontinuity.

## M006-D04 — Read KWS results inside the decode-ready loop

After every `decode()`, read the stream's current keyword result and reset immediately on a hit. Stop further queued audio after first positive result. This matches the upstream streaming example and reduces the chance that a later decode changes the result before it is observed.

## M006-D05 — Do not report intentional AudioRecord shutdown as a capture failure

`AudioRecord.stop()`/`release()` can interrupt a blocking read. Only emit read-failure events when the service is still marked running; teardown-induced exceptions are expected and must not override STOPPED UI state.


## M006 review decision — native microphone stop must be reader-exit confirmed

A successful `stopService()` request or elapsed timeout does not prove that the blocking AudioRecord reader thread has exited. Native `stopped` is therefore emitted only after the reader's finalization path has run and the recorder release has been attempted. If bounded stop/release does not unblock the reader, NORYX keeps the state uncertain and refuses re-arm. Dart retains the EventChannel until a delayed acknowledgement arrives; it stops PCM forwarding immediately while waiting. This is deliberately fail-closed even if it requires restarting the app after a permanently stuck OEM driver.


## M006-D06 — Keep AudioRecord lifecycle off Android main thread

All AudioRecord hardware calls must remain off the Service main thread. The `NORYX-AudioCapture` owner performs configuration query, construction, start, blocking read and guarded release. Stop attempts execute on `NORYX-AudioStop`; after that worker settles, the capture owner can retry stop before release. The Service main thread remains available for Activity/MethodChannel/notification and cancellation coordination. Cancellation is checked after slow startup stages. This is source-level architecture; Android instrumentation is still required.

## M006-D07 — Keep foreground visibility until the exact reader exits

A stop request does not remove the microphone foreground notification while the reader thread remains alive. The notification enters a visible stopping state. A correlated STOPPED is published only after the exact reader thread is dead and the guarded release attempt has completed. There is no timeout-based success path. A permanently blocked OEM driver leaves the assistant in an uncertain/stopping state and blocks re-arm.

## M006-D08 — Serialize pending acknowledgements against reader lease release

A process-wide reservation owns the immutable service/capture/thread tuple and pending stop IDs. When the lease is removed, pending IDs are copied while holding the same lock before events are published. A start arriving while the service drains must first sweep a dead lease, then either attach to the live lease or be rejected. It must never open a second reader.

## M006-D09 — Consumer detachment is a microphone stop request

EventChannel cancellation and Activity destruction cancel both a pending START and any active reader through the same reader-safe protocol. A pending request with no reader is settled before service cancellation, and a late start intent is rejected using its cancellation tombstone. There is no silent microphone continuation without an attached consumer.


## M007-D01 — Explicit caller principal and UI-only policy until authenticated sessions exist

Every deterministic `ActionRouter.execute` call must specify a principal. Only interactive UI is allowed today. The `verifiedVoiceSession` enum is intentionally denied because it is not a credential; do not enable it until a short-lived session-bound grant can be validated after actual owner speaker verification. The policy is app-layer defense-in-depth, not a sandbox.

## M007-D02 — One-use exact-target call confirmation

Resolve contacts before showing a confirmation. Bind the challenge to immutable normalized candidate tuples, expire it after two minutes, cap pending requests/candidates and consume it before validation/handoff. Use `ACTION_DIAL` only; the Android dialer remains responsible for the final Call tap. Never add direct `ACTION_CALL` as an implicit shortcut.

## M007-D03 — Privacy-minimized, fail-closed pre-dispatch audit

Persist the authorization decision before a native action. If the app-private runtime journal is not initialized or the write fails, do not dispatch. Record only principal, capability, decision/outcome and exception type. Do not record raw user text, contacts, numbers, note/email bodies or screen text. An outcome-log write after an irreversible OS handoff is best effort; never report that completed OS action as rolled back.


## M007-D04 — Closed-world capability allowlist

Only seven reviewed deterministic capabilities are currently admitted for the interactive UI. New enum values are not allowed by default: the explicit set must be reviewed and tests updated before any capability can be added. Native contact-query and dialer validation independently enforce the same length/number bounds as Dart.

## M007-D05 — Bound and serialize the local action audit journal

The app-private journal is a required pre-dispatch audit dependency. Serialize all append and read operations through one FIFO chain, bound individual encoded events and active log size, retain one rotated prior segment, and cap readback lines. A required write validation/filesystem failure must propagate to the action router and block dispatch. This reduces disk-growth and concurrent-write ambiguity but does not make the journal encrypted, tamper-proof or forensically complete. Do not describe it as such.


## M008.1 reminder durability decisions

- Keep SQLite as the user-facing reminder store and add an Android-private bounded ledger so native alarm receivers can deliver without loading Flutter.
- Use `AlarmManager.setAndAllowWhileIdle()` instead of exact-alarm APIs. User reminders may be delayed under Android power management; do not claim precise delivery and do not request `SCHEDULE_EXACT_ALARM` without a separately justified product requirement.
- Store IDs as explicit PendingIntent data URIs and mark PendingIntents immutable. Never take notification title/body from broadcast extras; receiver reads the app-private ledger.
- Boot receiver only re-arms reminders. The assistant and microphone remain user-armed and never start as a boot side effect.
- Do not classify an overdue reminder as missed on ordinary Activity resume; only deadlines that passed while booting/off are `missed`. Recover overdue rows after process/force-stop by rearming them shortly in the future.
- Post the notification before committing `fired`; retain the ledger if notification post or terminal commit fails. Use stable notification IDs so retry replaces the alert.
- When Android notification delivery is disabled, commit visible `blocked` rather than pretending the reminder fired.
- Apply terminal outcomes to SQLite transactionally before acknowledging native records; a failed DB write must leave native outcomes retryable.


## M008.1 reminder ledger recovery hardening

- Do not evict unacknowledged terminal reminder outcomes to make space. Fail closed before changing/removing pending state or cancelling its volatile AlarmManager registration.
- Commit native terminal/pending state before cancelling an alarm. An orphan alarm after a crash is harmless because the receiver reloads the durable ledger and will no-op when the pending record is absent; a failed commit leaves a retryable pending alarm.
- Persist a boot-recovery marker before missed-deadline classification and clear it only after the missed-state transaction is committed. Foreground Reminders reconciliation syncs old terminal outcomes first, then retries the boot pass; this avoids silently treating powered-off missed reminders as ordinary overdue reminders when the terminal ledger was full at boot.
- Treat malformed/over-capacity persisted reminder JSON as an error; do not silently discard otherwise valid reminders/outcomes.
- Bound orphan-cancel cleanup to 256 cancelled SQLite rows per screen load, matching the native pending reminder cap.

- Use read-only `Settings.Global.BOOT_COUNT` (API 24+) as a secondary reboot detector when the app could not receive the boot broadcast, such as when the package was force-stopped. If unavailable, retain BOOT_COMPLETED marker-only behavior; never request permission to write global settings.


## M009/M010 operational acceptance decisions

- Keep the PowerShell build pipeline build-only. It must not depend on a connected phone or automatically install/launch after compilation.
- APK verification is a separate, fail-closed step: inspect ZIP integrity, package ID, minSdk/targetSdk, DEX presence, apksigner verification, zipalign verification and SHA-256. Metadata/signature success is not runtime acceptance.
- Require Python 3.10+ for the deterministic APK/device evidence tooling. Keep it standard-library-only.
- Make ADB optional for source/build preflight and mandatory only for physical-device acceptance.
- Default device reporting is read-only and omits the ADB serial. Accept exactly one authorized USB realme device, or require exact serial selection when more than one is present. Reject emulators, network ADB and targets not positively identified as realme.
- Require explicit `--install` and `--launch`; install re-runs APK verification; launch requires the package path to exist. Never auto-uninstall, clear app data, grant permissions, change system settings or perform calls/messages/email.
- Keep the previously reviewed Flutter 3.50.1+/Dart 3.14+, AGP 9.3.1/Gradle 9.5.0/KGP 2.4.20/JDK 17 toolchain pins. Do not change pins until the actual Windows dependency/build result gives an actionable compatibility failure.


## M010.1 — pre-install compatibility and command timeout policy

- A successful APK signature/metadata check does not by itself prove the APK can run on the selected handset. Before the mutating `adb install` call, compare the verified APK `minSdk` with the device's numeric API level. Unknown API or device API below minSdk fails closed.
- Parse the APK's declared native ABI set and compare it with the device's supported ABI set. Native APKs with missing device ABI evidence or no ABI intersection fail closed. APKs with no native ABI metadata are not rejected solely due to a missing ABI property. Android package manager remains the final authority; this is an early, explanatory preflight.
- Convert native-command timeouts to sanitized errors that identify only the executable and timeout duration. Never echo raw argv into an error because it can contain device serials or future credential-bearing values. A timeout is failure, never a successful device action.
