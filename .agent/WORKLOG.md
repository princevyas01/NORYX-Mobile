# Work log

## 2026-12-19 / Milestone 001

- Confirmed `/mnt/data` had no uploaded source archive.
- Searched the Library for the two named NORYX ZIPs; no matching files were returned.
- Confirmed this execution container has Java 21 and Git, but no `flutter`, `dart`, `adb`, or `gradle` executable. No network DNS is available from the container.
- Researched Flutter 3.50 release, Android foreground microphone constraints, Android Keystore, sherpa-onnx platform support, llama_flutter_android requirements, and current package versions.
- Created a new source workspace rather than claiming to modify the missing previous scaffold.
- Implemented the deterministic mobile application foundation, local notes/reminders, native bridge, confirmation-first dialer, explicit Gemini consent path, model import manifest, and recovery files.
- No compilation, package resolution, APK build, or physical-device verification has been performed in this environment.

## 2026-12-19 / Milestone 002: cloud-consent and model-import hardening

- Added a credential-store interface so the Gemini service can be tested with an in-memory fake and mocked HTTP client without touching Android secure storage or the network. Model IDs loaded from secure storage are revalidated before URL construction to reject corrupted/path-like values. Model IDs loaded from secure storage are revalidated before URL construction to reject corrupted/path-like values.
- Added a separate persisted Gemini-enabled flag. Missing or false values mean disabled. The network service now refuses key validation and generation unless enabled, and checks again immediately before dispatch.
- Changed key removal to close the integration gate before deleting credentials. Kept separate confirmation for API-key validation and exact task-specific confirmation for every generation request.
- Wrapped Gemini chat preflight in error handling so secure-storage failures surface as visible messages rather than unhandled asynchronous errors.
- Hardened model imports: sanitized leaf names; rejected manifest, backup and staging suffixes; generated collision-safe destinations; copied into `.part` before rename; cleaned partial and copied files on failure; and protected a committed manifest from nonessential backup/journal cleanup failures.
- Added 12 Dart regression-test cases across domain/model and Gemini policy groups for disabled network requests, metadata-only validation shape, exact approved payload, grant replay, expired grants, a disable-before-dispatch race, unsafe stored model IDs and reserved model filenames. These tests are **not run** because Dart/Flutter are unavailable.
- Expanded `tooling/verify_workspace.py` from 12 to 23 structural assertions. Final invocation passed 23/23. Also re-ran `git diff --check`, `sh -n android/gradlew`, and YAML/JSON parsing successfully.
- Flutter dependency resolution, Dart formatting/analyzer/tests, Android compilation, APK generation, ADB installation and physical device tests remain not run.

- Committed milestone 002 source as `fe91ca46ba2fa6f495ed701f7df0b197b46409c6` (`feat: harden Gemini consent and model imports`).

## 2026-12-19: Milestones 003 and 004 execution

- Imported the Milestone 002 ZIP into a new working tree and inspected the actual Dart, Kotlin, Gradle, manifest, test and recovery files before editing. The archive did not contain `.git`; prior commit hashes in its BUILD_STATE are historical metadata only. A fresh Git history is initialized for this delivered snapshot.
- Re-ran `python tooling/verify_workspace.py`: 23/23 passed before edits.
- Inspected tool availability: Java 21.0.12 and Python 3.13.5 are available; Flutter, Dart, Android SDK, ADB, Gradle and PowerShell are absent.
- Tried DNS connectivity against Flutter, Android SDK and Maven distribution hosts. All failed to resolve. Therefore no toolchain install, Pub dependency resolution, Dart format/analyze/test or Android build could run.
- Researched official Flutter 3.50 Android toolchain requirements and regressions. Updated `pubspec.yaml` to require Flutter >=3.50.1 and Dart >=3.14.0. Existing AGP 9.3.1 / Gradle 9.5.0 / KGP 2.4.20 / JDK17 target are retained because these align with Flutter 3.50 template versions.
- Added `tooling/verify_build_environment.ps1`, which inventories Flutter/Dart/JDK/Android SDK Platform 36/Build-Tools/Platform-Tools/Command-line Tools/NDK and saves Flutter doctor output without changing machine configuration.
- Added `tooling/collect_device_report.ps1` and `documentation/DEVICE_DISCOVERY.md`. The script selects one authorized realme device, refuses emulators and obvious network-debugging targets, omits the serial from saved reports, and captures OS/ABI/SoC/CPU/RAM/storage/GPU-feature/battery/thermal evidence. It does not install or stress the phone.
- Added `documentation/BUILD_BASELINE.md` with exact build acceptance criteria and explicit NOT RUN statuses.
- Extended the dependency-free workspace checker with five additional build/device prerequisite checks.
- Final static checker result: 28/28 PASS. This is structural verification only; PowerShell syntax and Flutter compilation remain unverified because those tools are unavailable.
- Exact next action: on Windows run `tooling\verify_build_environment.ps1`, resolve prerequisites, then `tooling\collect_device_report.ps1`. After collecting the report, run `tooling\verify_and_build.ps1` and record actual `pub get`, format, analyzer, test and APK results.


## 2026-12-19: deeper Milestone 003-004 engineering review

- Re-inspected the actual Gradle pins, custom Gradle launchers, checksum properties, build scripts, device discovery script, state files, manifest, Dart source and test report rather than relying on the previous short delivery summary.
- Confirmed from current official documentation that Flutter 3.50 template pins AGP 9.3.1 / Gradle 9.5.0 / KGP 2.4.20 are aligned; KGP compatibility covers this pair. Confirmed the exact Gradle 9.5.0 bin ZIP SHA-256 against Gradle's official checksum publication.
- Confirmed `llama_flutter_android 0.2.6` requires Android API 26+ and NDK r27+, documents ARM64/Vulkan support, and remains a provisional dependency because pub.dev marks the publisher unverified and runtime/build is unverified.
- Explicitly separated `compileSdk=36` from `targetSdk=35`. API 35 is kept temporarily for direct sideload validation; Google Play API 36 migration is a release gate.
- Hardened preflight: stable Flutter channel, Flutter-selected Java version, Flutter doctor Android toolchain readiness, exact Build-Tools 36.0.0 binary checks, and existing Platform/NDK checks.
- Hardened build script: mandatory preflight and hard failure if Pub fails to generate `pubspec.lock`; broadened realme identification using manufacturer/brand/RMX model metadata.
- Hardened device report: requires USB transport, parses non-contiguous CPU lists, records GPU property hints and reports NNAPI deprecation as an interpretation limit.
- Added `documentation/MILESTONE_003_004_REVIEW.md`; updated device/build docs, decisions, task tracker, test report, state and resume files.
- `python tooling/verify_workspace.py`: 31/31 PASS. `sh -n android/gradlew`: PASS. `git diff --check`: PASS. PowerShell, Flutter, Pub, Gradle and ADB still not installed; no APK/device report exists.


## 2026-12-19: slower review corrections after user feedback

- Re-ran the actual source checker after reading the Milestone 003/004 scripts and documentation in detail. Identified that AGP 9's compatibility flags were not explicitly checked into `android/gradle.properties`, even though the project still applies KGP and uses the legacy Android DSL.
- Added `android.builtInKotlin=false` and `android.newDsl=false` as the documented transitional Flutter 3.50 compatibility bridge, and added a preflight/static assertion. Flutter says direct Gradle invocations do not auto-add these flags; KGP application is deprecated on AGP 9 and migration is deferred until all plugins are verified.
- Corrected build/install behavior so optional battery/thermal `dumpsys` failures are recorded as unavailable instead of aborting a successful APK build path.
- Hardened executable discovery in the preflight to prefer a command's actual path and fall back to its source/definition.
- Refreshed the static checker to 33 assertions. The latest run passed 33/33. `sh -n android/gradlew` and `git diff --check` passed after these changes.
- Current execution environment still lacks `powershell`/`pwsh`, Flutter, Dart, Android SDK, ADB and Gradle; no PowerShell parser, Pub solver, Dart test, APK build or device operation could be executed.


## 2026-12-19 / Milestone 005: local GGUF runtime foundation

- Inspected the existing GGUF adapter, model-store manifest verification, Android device telemetry bridge, Chat routing, Model Manager, app lifecycle callbacks and test architecture before modifying the runtime path.
- Added a bounded GGUF v2/v3 header parser. It extracts model identity, architecture/context/attention fields, declared license/repository data and dominant tensor type. It has hard limits for header size, metadata keys/counts, strings and arrays; rejects duplicate/NUL/empty keys, invalid booleans, incorrect captured-field types, high-bit uint64 values and truncated/out-of-range fields. Tensor descriptors and weight payloads are explicitly not parsed.
- Added model metadata value objects, dominant tensor-type labels and a guarded single-sequence F16 KV-cache estimate with dimensions/GQA/overflow rejection.
- Added a conservative local admission policy using Android physical RAM, available RAM, low-memory flag/threshold, ABI, thermal status, context metadata, estimated weights, KV cache and runtime overhead. Unknown/inconsistent readings fail closed. Documented that the estimate is a refusal heuristic, not a native allocation guarantee.
- Added secure on-device context/thread/token settings. CPU-only mode is forced; no model is selected or loaded by default. Model selection reads metadata only.
- Reworked local model loading/generation lifecycle: recheck model-store SHA-256, GGUF header and live device resources; serialize all native controller operations; cap generation output and duration; poll RAM/thermal every 8 seconds and after generation; unload after completion/failure/cancel. A timed-out native load retains ownership and blocks another controller until the original future settles.
- Added app-background and Android memory-pressure unload hooks. Android Kotlin telemetry now exposes `MemoryInfo.totalMem`, `availMem`, `lowMemory` and `threshold`. UI surfaces current physical/device resource values and memory admission warnings.
- Updated Chat routing so deterministic actions precede the selected local model. The LLM is text-only, is told it has no device tools, and cannot perform or claim native actions. No automatic cloud fallback was introduced.
- Exact-pinned `llama_flutter_android 0.2.6`; the 0.2.6 changelog claims Vulkan is compiled into the `.so`, but the uploader is unverified and the exact binary/handset path is not independently confirmed. Keep CPU-only until artifact audit and device benchmarks.
- Added extensive Dart fixture tests for parser adversarial cases, KV estimation, RAM admission, invalid thresholds, thermal stops, thread limits and configuration clamping. Tests are written but not run.
- Fixed two static checker assertions after the first expanded run; the final checker passed **54/54**. Also parsed 7 Android XML files and 2 JSON state files, resolved 63 relative Dart imports, checked shell syntax and Gradle checksum references, and ran `git diff --check`.
- Tool availability remains unchanged: no Flutter/Dart, Android SDK, ADB, Gradle or PowerShell; no physical realme handset. Therefore Dart tests, dependency resolution, APK build, native model load/generation and device benchmarks were not run.
- Added `documentation/MILESTONE_005_LOCAL_RUNTIME.md` with design boundaries, formulas, lifecycle, dependency decision, test matrix and exact unresolved gates.


## 2026-12-19 / Milestone 005 deeper review addendum

- After first admission, dispose any prior resident model and take a new Android resource snapshot. Re-run admission against the post-release state and use that state for CPU-thread selection. Added a static invariant for the required order.
- Added current app process bitness reporting using `android.os.Process.is64Bit()` (API 23+, minSdk 26) and fail-closed policy requiring both an arm64-capable device and a 64-bit process. Added 32-bit-process refusal test and domain mapping assertions.
- Reviewed pub.dev 0.2.6 API reference signatures for controller load/generate/stop/dispose and ChatMessage constructor. This confirms the documented Dart API shape, not the resolved package archive or native runtime.
- Latest source checker: **57/57 PASS**. Dart tests: 41 new + 12 existing, NOT RUN. No Pub lock, APK, physical handset report, model-load benchmark or native `.so` inspection.


## 2026-12-19 / Milestone 005 precision and regression pass

- Corrected Android memory terminology after checking `ActivityManager.MemoryInfo`: `totalMem` is the amount of system memory accessible to the kernel, not an OEM virtual-RAM expansion or retail capacity field. The Model Manager now labels it `System RAM (kernel accessible)`. The model admission still relies on `totalMem`, `availMem`, `lowMemory` and `threshold`; it does not read Android `advertisedMem` or OEM expansion figures.
- Reconciled the `llama_flutter_android 0.2.6` evidence. The current changelog says Vulkan is built into the native `.so` and `detectGpu()` is available, and reports disposal/stream fixes. The uploader remains unverified on pub.dev. NORYX documents the claim accurately but keeps `gpuLayers=0` pending direct archive/ABI binary audit and real-device testing.
- Added a regression test that maps `general.file_type` values 0-18 using the GGUF dominant-file-type enum, plus a future/unknown value. Kept it distinct from the per-tensor `ggml_type` enum.
- Added a cancellation epoch recheck immediately before dispatching native `generateChat`, after asynchronous preflight and resource-monitor setup.
- Updated runtime, research, third-party notice, decision, model, test, and resume documentation. Renumbered milestone 005 decisions to avoid duplicated decision IDs.
- Latest checker result before this documentation-only pass: 62/62 PASS. A new static guard for kernel-accessible RAM versus OEM virtual/advertised RAM is being added; final run will be recorded below.
- Dart tests remain NOT RUN. No Flutter/Dart/Android SDK/ADB/PowerShell or handset is available here.


- Final review run: `python3 tooling/verify_workspace.py` **63/63 PASS**; `python3 -m py_compile tooling/verify_workspace.py` PASS; `sh -n android/gradlew` PASS; `git diff --check` PASS. Confirmed 42 + 12 = 54 Dart test declarations; tests are still NOT RUN.


## 2026-12-20 — Milestone 006 extended review and hardening

- Performed a second source review across Dart KWS pack validation, model store, PCM conversion, worker isolate, engine lifecycle, VoiceService, Security Centre, Kotlin AudioRecord service, EventChannel transport and Android permission gate.
- Reconfirmed upstream sherpa stream loop contract and corrected keyword result retrieval/reset to happen immediately after each `decode()` inside `while (isReady)`; terminate worker processing after first hit so buffered post-wake frames are not decoded.
- Worker stop now waits up to three seconds for isolate exit when startup failed before command-port publication, allowing the worker `finally` path to release native objects. A hard kill remains a bounded fallback.
- Kotlin AudioRecord read errors during an intentional stop/release are now suppressed when `running` is already false; actual failures while running still propagate.
- Security Centre now retains a wake detection if it arrives before `startArmed()` completes and explicitly documents that Android 13 does not require POST_NOTIFICATIONS just to start an FGS; NORYX's grant requirement is a stricter drawer-visibility policy.
- Added five static invariants for these failure paths and semantics. Full checker result and final counts are recorded in the cumulative test report.
- No Dart, Kotlin/Android or physical device run is claimed. Environment constraints remain unchanged.


## 2026-12-20 — M006 stop-path review repair

- Re-opened the M006 source and ran the source verifier. The first clean run exposed a brittle check spelling mismatch; while reviewing the actual implementation, identified a real native race: VoiceCaptureService could emit STOPPED after a bounded join even when AudioRecord's read thread remained alive.
- Changed VoiceCaptureService to retain the reader reference, release the AudioRecord at most once, and emit STOPPED only after the reader's `finally` path confirms exit. A start request is rejected if a prior reader is still alive. If an OEM driver never returns from read, no successful stop ACK is fabricated.
- Changed SherpaSpeechEngine to stop forwarding PCM immediately, retain EventChannel listening after an unconfirmed stop, wait for a delayed stop ACK even when `stopService()` returns false, and use an ACK generation counter to avoid missing a status event arriving while the MethodChannel call is pending. Re-arm remains blocked until a native ACK is observed.
- Corrected test inventory discovered during review: 7 model-store recovery tests and 6 voice lifecycle tests; the total is 95 (42 local-runtime + 12 existing regression + 41 M006). The prior reports incorrectly stated 92 because the last two test files had grown after the earlier count.
- Re-ran structural and packaging checks. Python source-packager tests: 6/6 PASS. Dart tests, Kotlin/Android build, AudioRecord runtime behavior and realme hardware behavior remain NOT RUN.

## 2026-12-20 / M006 extended stop-dispatch failure-path review

- Re-ran the full dependency-free verifier against the current native source. It reported 104/105 because a checker compared a two-line Kotlin comment as one literal. Inspected each predicate; there was no source failure in that assertion. Normalized the source comment to one line and the checker passed 106/106.
- Reviewed the stop-thread creation failure branch rather than treating it as an impossible condition. The previous fallback called `AudioRecord.stop()` and `release()` directly on the main thread if worker creation/start failed. Removed that fallback. The native path now resets the coalescing flag, emits `AUDIO_STOP_DISPATCH_FAILED`, retains the process-wide lease and withholds STOPPED.
- Added a retry route in `VoiceCaptureService.requestStop`: after correlating the stop ID to the process-wide reservation, it retrieves the retained old owner and calls its stop routine before asking Android to stop the Service. A later explicit stop can retry worker dispatch even after the Service instance has been destroyed; no replacement Service is started.
- Added source assertions for worker-failure fail-closed behavior, absence of native stop/release/join calls in `stopCapture`, reader-finally release ordering, matching dead-thread lease completion and retained-owner stop retry. Final workspace checker: **108/108 PASS**.
- Re-ran source packager regression tests: **6/6 PASS**. Parsed all three Python tooling files with `ast.parse` without generating bytecode caches.
- Updated M006 documentation to distinguish reader exit/release attempt from a guarantee against OEM driver defects. Identified and recorded a remaining start-path limitation: `AudioRecord.getMinBufferSize`, construction and `startRecording` still run synchronously in the Service start callback and should move to a cancellable worker/state machine before production use.
- Refreshed project status, delivery report, test report, recovery notes and both build-state JSON files. Current test inventory is **95 declared Dart cases, NOT RUN**.
- Environment remains unable to run Flutter/Dart, Android SDK/Kotlin Android build, ADB, PowerShell or physical-device tests. No APK, Pub lockfile, model weights, realme report or runtime benchmark is claimed.

## 2026-12-20 / M006 recovery checkpoint and local Git provenance

- Ran the complete final source checks after the M006 stop-path updates: 108/108 static assertions; 6/6 archive unit tests; Python AST 3/3; Android XML 7/7; state JSON 2/2; pubspec YAML; 71 relative Dart import targets; `sh -n android/gradlew`.
- Initialized a fresh local `main` repository because the incoming source snapshot did not contain `.git`. Created source baseline commit `80f5a05eab0f642e93f699eb61e228562fb15df7`. No upstream commit objects or remote are claimed.
- `git diff --cached --check` initially reported intentional Markdown hard-line-break spaces across historic and new documents. Re-ran with `core.whitespace=-blank-at-eol`, which preserves Markdown formatting while still checking other whitespace errors.
- Added checkpoint 014, updated both build-state JSON files with source provenance, and aligned STATE/RESUME/LAST_KNOWN_GOOD to the current test count and current M006 limitations.
- Final archive packaging and archive integrity/SHA verification are the remaining actions in this delivery session. No SDK/device verification became available.


## 2026-12-20 — M006 native start/stop lifecycle review checkpoint 015

- Continued source review of `VoiceCaptureService`, `MainActivity`, `VoiceAudioStream` and `SherpaSpeechEngine` after the previous milestone handoff. Confirmed the AudioRecord configuration/start path is now owned by `NORYX-AudioCapture`, not the Service main callback.
- Found a race in process-lease acknowledgement publication: the reader's pending capture ID set was iterated without taking `processReaderLock`. Changed publication to snapshot the IDs while holding the lock after the lease is detached, avoiding concurrent iteration/mutation.
- Found a stale lease recovery edge: a new start delivered to an instance already marked as draining could attach to a reader that had exited if the daemon watcher had failed to start. Added a lease sweep before attaching the new request, so an already-dead lease can be completed instead of stranding the new request.
- Hardened consumer detachment when a start request is pending but no process reader exists: the pending request is settled before `stopService` can cancel a not-yet-delivered start; its cancellation tombstone still rejects a late `ACTION_START`.
- Added three static contract assertions for locked waiter snapshots, stale-lease sweep before new waiter registration, replacement start rejection while a previous reader remains, and a fourth assertion for pending-start detach settlement. The workspace checker now reports **120/120 PASS**.
- Re-ran source package unit tests: **6/6 PASS**. Python AST parsing **3/3**, Android XML **7/7**, JSON **2/2**, pubspec YAML, 71 relative Dart imports, Gradle shell syntax/checksum checks and `git diff --check` all pass.
- Attempted Kotlin compilation of `MainActivity.kt`, `VoiceCaptureService.kt` and `VoiceAudioStream.kt` with the available `kotlinc` but no Android/AndroidX/Flutter classpaths. Compilation was blocked by unresolved platform symbols (843 diagnostics); no parser/syntax diagnostic was observed. This is not recorded as a successful build.
- Corrected recovery and status documents: AudioRecord initialization, builder, start, read, stop and release are now all documented as off-main. Updated the next gate to real Windows Flutter/Gradle build plus physical realme instrumentation.
- Remaining limitations are unchanged: no Flutter/Dart/Android SDK/ADB/PowerShell or phone; 95 Dart cases remain unrun; no Pub lockfile, APK, executable ONNX graph or model weights.


## 2026-12-20 — M006 native compile smoke check and fatal-exit hardening (checkpoint 016)

- Added `tooling/check_kotlin_service_syntax.sh` plus documented test-only API facades. Kotlin 1.9.0 successfully compiled the actual `VoiceCaptureService.kt` and `VoiceAudioStream.kt` against these facades. This is a syntax/internal type-consistency check only; it does not validate Android SDK/AndroidX/Flutter embedding signatures, Gradle integration, resources or runtime.
- Added two static workspace assertions for the reproducible Kotlin facade check and unexpected non-`Exception` reader termination. The full source checker then passed **122/122**; checkpoint 017 adds the final exceptional-teardown assertion and brings the current count to 123/123.
- Hardened the capture worker `finally` path: if an unexpected throwable bypasses `catch (Exception)` while `running` is still true, it transitions to fail-closed shutdown and retains the stopping foreground notification through reader-exit acknowledgement.
- Re-ran package-source unit tests: **6/6 PASS**. `sh -n` passed for the Gradle bootstrap and Kotlin smoke-check script. Standard `git diff --check` passes after removing trailing spaces from current generated status reports.
- Actual Flutter/Dart tests, Android SDK/AGP build, APK, ADB and physical realme instrumentation remain NOT RUN. 95 Dart tests remain declared and unexecuted. No claim is made that the API facades substitute for the real platform classpaths.
- Documentation precision correction: stop attempts run on the separate `NORYX-AudioStop` daemon; the `NORYX-AudioCapture` owner performs configuration/start/read/release and may retry stop after the daemon settles. All AudioRecord hardware calls remain off the Service main thread.

- Milestone 006 exceptional-finalizer follow-up: wrapped the capture-owner stop/state check so a non-`Exception` failure cannot skip the single guarded `AudioRecord.release()` attempt; nested finalization ensures reader-exit watcher dispatch still happens if release or notification update throws. Static source contracts now pass **123/123** and the Kotlin service/stream facade compile passes again.
- Thread-ownership precision: every AudioRecord hardware call remains off the Service main thread, but not every call is on one thread. `NORYX-AudioStop` attempts stop; the capture owner performs configuration/start/read/guarded release and can retry stop after the daemon settles.

## 2026-12-20 — M006 exceptional AudioRecord teardown follow-up (checkpoint 017)

- Reviewed the capture-owner `finally` path for native API errors outside Kotlin `Exception`. The prior finalizer could skip the one guarded release attempt if accessing `recordingState` or calling `stop()` propagated an `Error`; it could also skip reader-watcher dispatch if release/notification work failed.
- Wrapped recorder state/stop handling with a `finally` that reaches `releaseRecorderOnce`, then placed watcher scheduling in a deeper `finally` around state/notification cleanup.
- Added source contract coverage for both finalizer guarantees and a dedicated stop-path review document with thread ownership, failure matrix and physical-device acceptance steps.
- Final source checker: **123/123 PASS**. Kotlin 1.9.0 service/stream compile against test-only platform facades: PASS. Packager tests: **6/6 PASS**; XML, JSON, YAML, AST, import, shell and whitespace checks pass.
- Still not verified: Dart tests, real Android SDK/AGP compilation, APK, ADB install, realme AudioRecord behavior, sherpa native artifact loading or actual ONNX KWS graph. No hardware guarantee is inferred from source review.

## 2026-12-20 — M006 source archive executable-mode follow-up (checkpoint 018)

- Tested the actual extracted release archive, not only the in-workspace files. The first extracted-package run exposed that the deterministic ZIP writer normalized all entries to mode `0644`; consequently the Kotlin syntax smoke script could not be launched directly after extraction even though it ran in the workspace.
- The first attempted fix was insufficient: it read `file.stat()` after file collection, so the last collected file's mode was applied to every ZIP entry. The extracted archive still reported `0644` for `gradlew` and the Kotlin syntax helper. No false delivery claim was made; archive extraction exposed the defect.
- Fixed `tooling/package_source.py` to carry each file's mode in the archive entry tuple, preserve executable mode (`0755`) for checked-in POSIX launchers, and keep normal source/manifest files at `0644`.
- Extended the packager regression test to assert both executable and non-executable ZIP modes, and strengthened the workspace contract. Current verifier: **124/124 PASS**; packager suite: **7/7 PASS**.
- Regenerate and extract the final ZIP; execute the included Kotlin syntax script directly from the extracted archive and verify Gradle/helper executable bits. Android build and physical-device checks remain blocked by absent toolchain/device.

## 2026-12-20 — M006 checkpoint 019 source recovery and package finalization

- Recovered the complete project source from the prior `NORYX_MOBILE_FLUTTER_MILESTONE_006_REVIEWED.zip`. The release ZIP correctly excluded `.git`; this continuation therefore initialized a fresh local Git repository rather than pretending that previous-session commit IDs were reachable.
- Added checkpoint 019 and updated authoritative STATE, RESUME, LAST_KNOWN_GOOD, status, test and delivery documents to point to the actual recovered source state.
- Added a static source-contract check requiring the state, resume and project status to reference checkpoint 019. Current checker: **125/125 PASS**; packager unit tests: **7/7 PASS**.
- Re-ran source-level Kotlin facade compilation, Python AST, Android XML, JSON/YAML, relative-import and shell checks. These are source/structure checks only; no Flutter/Android SDK build or physical device test is claimed.
- Current source package count before packaging: 141 project files plus the internal SHA-256 manifest, for 142 ZIP entries. A fresh extraction test remains part of final archive acceptance.


## 2026-12-20 — M007 Action Security source implementation (checkpoint 020)

- Recovered and validated the M006 reviewed ZIP and detached SHA-256 before continuing. The incoming archive had no `.git`; the current workspace starts from recovered baseline `20fa4f3ec0cd250de27738d0a6ee72ee2d4336b3`.
- Read the saved master plan and selected its numbered Milestone 007 scope: Action Security. Speaker verification remains a separate hard prerequisite before production voice, not work silently merged into this milestone.
- Added central `ActionPrincipal`/`ActionCapability` policy. `ActionRouter.execute` now requires an explicit caller principal; only interactive UI is accepted. Voice/LLM/background/external callers and unimplemented high-consequence actions are denied.
- Added bounded exact-target two-minute single-use call challenges and retained `ACTION_DIAL` only. A call candidate is validated and normalized; mismatched, stale, cancelled or replayed confirmations do not open the dialer.
- Added mandatory pre-dispatch audit persistence via `RuntimeJournal.recordRequired`. The audit records only principal/capability/outcome/error type, never command, contact or content payloads. A pre-dispatch journal failure blocks the action. Post-handoff outcome logging is best effort so an already completed OS action is not misreported as rolled back.
- Updated Chat UI, voice controller and Security Centre route/app lifecycle. The KWS diagnostic is stopped when the Security Centre route is covered/popped or app leaves foreground. Production voice remains blocked.
- Added 11 action policy tests and 13 router/audit tests, including issuance-audit failure revocation and oversized-call-query rejection. They are declared only; no Dart runtime was available.
- Added M007 source documentation, checkpoint 020 and updated roadmap/recovery state.
- Outstanding limitations: application-layer policy only; no Android biometric integration; no session-bound voice grant; no `ACTION_CALL`; no SMS/email/payment/deletion or security-setting operations; no Flutter build/device acceptance.


## 2026-12-20 — M007 policy and Android bridge hardening

- Converted UI action permission into a closed seven-capability allowlist. Unknown/future enum values now default to denied rather than inheriting UI authority.
- Fixed a chat-screen disposal edge case: cancelling a pending call after the chat route is removed no longer attempts a state update on an unmounted widget.
- Tightened Android-side defence in depth: contact lookup enforces the same 160-character maximum as Dart; native `ACTION_DIAL` accepts only normalized 6–15 digit phone numbers, aligned with challenge validation.
- Expanded the router audit tests to cover real contact-name query privacy, audit failure revoking the pending challenge, and overlong query rejection. Policy suite now has 11 declarations; router/audit suite has 13 declarations.
- Re-ran the workspace source checker after adding native guards: **136/136 PASS**. The 7 packager tests, 3 Python AST parses, 7 Android XML parses, 2 JSON parses, pubspec YAML syntax, 74 relative import checks, shell checks, Kotlin M006 facade compile and `git diff --check` also passed. Flutter/Dart and Android SDK builds remain unavailable.

## 2026-12-20 — M007 confirmation-label and UI type-safety hardening

- Added defensive normalization for contact names displayed in call confirmation: C0/C1 controls and Unicode bidi override/isolate characters are stripped, whitespace/newlines are collapsed, and raw/normalized label lengths are bounded. The exact number remains independently normalized and bound to the one-use challenge.
- Stabilized the selected contact in a final local before dialog capture, avoiding reliance on nullable-variable promotion across an async UI callback.
- Added two policy tests for bidirectional-control/newline sanitization and excessive contact-name rejection. M007 now declares 13 policy + 13 router/audit tests (26 M007; 121 source declarations total with M006 history). These remain NOT RUN without Flutter/Dart.
- Latest workspace checker after these additions: **138/138 PASS**; archive packaging and clean-extraction acceptance remain pending.


## 2026-12-20 — M007.1 audit-journal reliability hardening

- Recovered and verified the actual M007 working repository at `/mnt/data/noryx_m6_work`, branch `main`, clean at prior tip `1f59d6ad5e1ced8dd6af28a90adf191b392385ea`. The M007 ZIP sidecar SHA-256 matched the archive, ZIP CRC passed, and the extracted archive contained the expected action-security sources and recovery documents.
- Read `.agent/STATE.md`, `.agent/RESUME.md`, `.agent/TASK_TRACKER.md`, `.agent/MASTER_PLAN.md`, `.agent/TEST_REPORT.md`, checkpoint 020 and `documentation/MILESTONE_007_ACTION_SECURITY.md`. The correct next gate remains Flutter/Android build and physical realme acceptance. The next Android integration milestone must not begin before that gate; no real handset/toolchain is connected here.
- Re-ran the existing source verification before edits: 138/138 structural assertions, 7/7 source packager unit tests, Python AST parse, Kotlin microphone-service facade compile, shell syntax and `git diff --check` passed. Flutter/Dart, Android SDK, Gradle, PowerShell and ADB are still absent.
- Security review found that `RuntimeJournal` had no explicit serialization for simultaneous audit appends/readbacks and no bounds on the active JSONL file or event size. This could cause concurrent audit operations to be hard to reason about and allow unbounded disk use/readback memory growth.
- Updated `RuntimeJournal` with a FIFO async operation chain, failure recovery for later queued operations, 8 KiB per-record cap, 80-character event cap, 256 KiB active log rotation with one prior segment, and a serialized 500-line maximum readback (150 default). Required audit write errors are still surfaced to the action router and therefore block dispatch.
- Added a test-only injectable support-directory constructor and seven Dart test declarations covering concurrent writes, rotation, bounded reads, fail-closed initialization, oversized-event refusal and queue recovery.
- Added `documentation/MILESTONE_007_ACTION_SECURITY.md` addendum and will update all recovery/report files before checkpointing.
- Verification after this change: `tooling/verify_workspace.py` **141/141 PASS**; source packager suite **7/7 PASS**; Python AST **3/3 PASS**; Kotlin microphone source facade compile **PASS**; shell syntax **PASS**; `git diff --check` **PASS**. The six new Dart tests are NOT RUN; Dart format/analyzer/type checks are NOT RUN. No build/APK/device claims are made.
- Current declared Dart tests: **128**, all NOT RUN until Flutter/Dart are available.
- Exact next action remains Windows 11 toolchain preflight + authorized realme ADB device report + dependency resolution/analyze/test/debug APK build, then M006/M007 physical acceptance. Owner speaker verification remains blocked until this source baseline is built and device-tested.

- Follow-up review tightened migration/readback further: if an existing pre-M007.1 journal already exceeds the configured cap, rotation now retains only the last complete records within the cap; recent reads use bounded tail-byte reads rather than loading the entire legacy file. Added a seventh migration regression test declaration. Latest checker: **143/143 PASS**. These seven new Dart tests remain NOT RUN.

- Final journal review added crash-tail recovery: a partial last JSONL event is isolated before the next append, malformed/incomplete tail lines are skipped in diagnostic readback, and legacy oversize journals are copied forward only as complete bounded records. Added the eighth journal regression test declaration. The current total is **129 declared Dart tests**, all NOT RUN. Workspace checker remains **143/143 PASS**.


## 2026-12-20 — M007.1 best-effort diagnostic boundary and final static pass

- A second review found `RuntimeJournal.record` was described as best-effort but propagated write failures. This could make a completed model import or other non-security operation appear failed because its diagnostic event could not be persisted. Changed `record` to swallow non-security diagnostic errors while retaining `recordRequired` as the fail-closed security API.
- Added a regression declaration proving oversized diagnostic writes do not fail the user operation and that a later mandatory audit write still succeeds. Corrected the legacy migration test fixture to use the actual `{at,event,details}` JSONL schema so the readback test exercises the production filter instead of an invalid fixture.
- M007.1 now adds ten Dart regression declarations; overall source test inventory is 131 (95 earlier/M006 + 26 M007 + 10 M007.1). All Dart declarations remain NOT RUN because Flutter/Dart are unavailable.
- Re-ran the workspace checker, Python packager suite, Python AST, Android XML, project JSON, YAML syntax, relative import-path inventory, Kotlin M006 facade syntax compile, shell syntax and Git whitespace check. See the final `TEST_REPORT.md` for precise results.
- Next: package M007.1, verify the ZIP CRC/internal manifest/all file hashes/exclusions/executable modes/detached sidecar, extract into a fresh directory and re-run static checks. Then save a clean Git checkpoint. Windows Flutter/Android/realme validation remains the next hard gate before M008.


## 2026-12-20 — M007.1 boundary-alignment regression follow-up (checkpoint 023)

- Final review of `_readBoundedTailBytes` found that legacy-log compaction always discarded the first retained line whenever `offset > 0`, even when the offset already began immediately after an LF and therefore pointed at a complete record.
- Updated the helper to read the byte preceding the bounded window and skip a leading fragment only when the window starts inside a record.
- Added a focused Dart regression test that builds equal-sized records and deliberately aligns the retention-window offset to a record boundary; the test expects both complete retained records to survive.
- M007.1 now declares ten journal tests and 131 tests overall. All remain NOT RUN because Flutter/Dart is unavailable.
- Updated the structural checker to require the new regression and corrected test inventory; its expected total is 143 source assertions. Re-package and independently accept the checkpoint 023 archive before handoff.


## 2026-12-20 — M007.3 bounded cloud HTTP and metadata-consent boundary

- Inspected the only two production `GeminiService` construction sites (Chat and Settings) and verified that the validation method was protected only by a Settings dialog, not by a service-level consent capability.
- Added `GeminiValidationConsent`, bounded request identifiers and two-minute single-use replay consumption through the process-wide registry. The Settings UI creates this grant only after positive validation-dialog approval.
- API keys are normalized to visible ASCII and capped at 512 chars; model IDs capped at 128; Gemini response bodies now use streamed processing with byte limits and total deadlines. Non-success response bodies are discarded under 32 KiB and never enter journal events.
- Added eight Dart regression declarations, bringing the current source inventory to 145; these have NOT been executed because Flutter/Dart are missing.
- Added M007.3 source documentation, research references, recovery checkpoint 025 and updated state/tracker/build metadata. Static checker 150/150 and packager tests 7/7 pass; Kotlin compile is against explicit test facades only. No Android SDK build or device tests.


## M007.3 source archive acceptance

Cumulative package `NORYX_MOBILE_FLUTTER_MILESTONE_0073_CLOUD_HTTP_BOUNDARY.zip` was independently checked and extracted into a fresh directory. The final archive contains 157 entries (156 project files + the internal SHA-256 manifest), 156/156 manifest digests match, ZIP CRC passes, paths are unique and traversal-safe, POSIX executable bits are preserved on `android/gradlew` and `tooling/check_kotlin_service_syntax.sh`, and the detached `.zip.sha256` sidecar matches the archive. The extracted copy passes the workspace source-contract checker **150/150**, packager tests **7/7**, shell syntax, Kotlin test-facade compile, Python AST 3/3, Android XML 7/7, JSON/YAML syntax, and 74/74 relative Dart imports.

This is source-package acceptance only. All 145 Dart tests remain NOT RUN; no Pub resolution, `dart format`, `flutter analyze`, Android APK, ADB installation or physical realme test has been performed.

## 2026-12-20 — M007.4 cancellable HTTP boundary

- Reviewed the M007.3 Gemini request lifecycle against the pinned `package:http` 1.6.x API and Dart redirect defaults.
- Replaced direct `Request` dispatch with `AbortableRequest` for Models API validation and generation. Both explicitly disable redirects.
- Added a single deadline covering response headers and response body handling. Failure, timeout and oversize paths complete the abort trigger.
- Added two Dart regressions for both network methods' redirect policy and abort signaling on response overflow. Declared test inventory is now 147, all NOT RUN.
- No dependency changes. Next gate remains Windows Pub/analyzer/tests/Android build and realme device acceptance.


- M007.4 source checker passed **153/153** and packager suite **7/7**. Supplementary checks passed: Python AST 3/3, XML 7/7, JSON 2/2, YAML 2/2, imports 74/74, shell syntax, Kotlin test-facade compile. The 147 Dart test declarations remain NOT RUN.


## 2026-12-20 — M007.4 clean-extraction archive acceptance

- Created `.agent/checkpoints/checkpoint_026.md` and aligned recovery metadata after the checker identified a missing referenced checkpoint. This restored the workspace checker from 152/153 to 153/153.
- Corrected M007.4 cancellation descriptions: the abort signal covers active request/stream processing failures; JSON decoding takes place after the response body has been completely consumed.
- Packaged `NORYX_MOBILE_FLUTTER_MILESTONE_0074_CANCELLABLE_HTTP.zip`. It contains 159 entries (158 project files + internal manifest). ZIP CRC, unique/traversal-safe paths, no symlinks, exact manifest coverage, 158/158 SHA-256 file digests, executable launcher mode metadata and detached sidecar passed.
- Independently extracted into `/mnt/data/noryx_m0074_acceptance`; extracted checker **153/153 PASS**, packager unit tests **7/7 PASS**, Python AST 3/3, Android XML 7/7, project JSON 2/2, YAML 2/2, Dart relative imports 74/74, shell syntax and Kotlin test-facade compile passed.
- The 147 Dart tests are still NOT RUN. Flutter/Pub/Dart/Android SDK/Gradle/ADB/PowerShell and the physical realme device are unavailable. No APK or runtime/device acceptance is claimed.
- Next action: Windows toolchain preflight and physical realme acceptance. Do not begin speaker-verification implementation before this gate.


M007.4 source and recovery changes committed on branch `master`: `2c33c58f54cbe6e9579e917409b1dc103e71c9f8` (`Complete M007.4 cancellable Gemini HTTP boundary`). Working tree was clean after this commit.


## 2026-12-20 — M008.1 durable reminder recovery

- Inspected the M007.4 source archive and carried forward its source baseline. No existing reminder schema migration was needed; the `reminders.status` column already exists.
- Added a bounded native SharedPreferences ledger and AlarmManager scheduling with immutable, unique reminder PendingIntents. Scheduling persists before arming, rolls back on alarm registration failure, and restores the prior terminal record when an update fails.
- Added a narrow `BOOT_COMPLETED` receiver protected by `RECEIVE_BOOT_COMPLETED`; it only restores user reminders and does not start the microphone or assistant. Uses inexact `setAndAllowWhileIdle`, intentionally avoiding exact-alarm special access.
- Added different recovery semantics: deadlines that elapsed while the phone was powered off become `missed`; a normal app resume re-arms due reminders without misclassifying inexact delay.
- Added SQLite-to-native reconciliation when opening the Reminders screen. This repairs the crash window between local DB insert and native alarm registration and re-registers scheduled records lost when Android clears alarms on force-stop.
- Changed notification delivery to read the payload from the private ledger, post first, and only then commit the `fired` terminal state. A stable notification ID makes retry replacement idempotent. Notification-disabled delivery becomes `blocked`, not falsely `fired`.
- Added native terminal-state to SQLite synchronization, with DB transaction completing before native acknowledgment.
- Added nine Dart test declarations for bounds and recovery fire-time normalization; they are NOT RUN because Flutter/Dart are unavailable.
- Added a JVM harness: 9 native policy assertions and 29 scheduler/receiver lifecycle assertions PASS against explicitly test-only Android/JSON facades. This is not Android SDK, Gradle, Doze, OEM or handset validation.
- Updated static source-contract verification, recovery docs and next-action metadata. Next: run the full checks, commit, package and independently extract the cumulative source ZIP; then Windows Flutter/Android/realme acceptance.


## 2026-12-20 — M008.1 recovery/capacity hardening (checkpoint 028)

- Re-reviewed native reminder state transitions after the first M008.1 smoke pass. Found and fixed an ineffective terminal-capacity check that inserted the record before testing the cap.
- Reordered `cancel` and delivery completion: terminal state and pending removal now commit before the volatile AlarmManager cancellation. A storage failure leaves both the durable pending record and its alarm available for retry.
- Added persistent `boot_recovery_pending` state. If BOOT_COMPLETED cannot record `missed` outcomes because the native terminal ledger is full, the marker survives. On Reminders screen load, the app first syncs/acknowledges old terminal records, retries native boot classification, then syncs newly missed outcomes before rebuilding SQLite scheduled rows.
- Added `reschedulePendingReminders` bridge method and bounded cancelled-ID cleanup (256 rows per screen load) for the uncertain channel-result window where native scheduling may have committed before Flutter received a platform error.
- Receiver notification/channel/terminal-commit exceptions are now contained so they do not crash the broadcast receiver. Pending state remains retryable, missing channels fail closed, and terminal ID records cannot be reactivated.
- Pending and terminal JSON parsing now rejects malformed records and over-capacity ledgers instead of silently skipping/truncating entries.
- Added Kotlin fake-facade smoke assertions for corrupt-ledger preservation, full terminal store, failed cancellation persistence, boot-marker retry and terminal ID immutability.
- Verification: structural workspace checker 162/162 PASS; packager unit tests 7/7 PASS; Kotlin reminder rules 9 assertions PASS; Kotlin scheduler/receiver lifecycle 48 assertions PASS; Android XML/JSON/YAML/import checks, Python AST, shell syntax and `git diff --check` are part of final archive gate. Dart 156 declarations remain NOT RUN. No Android SDK build/APK/ADB/device acceptance is claimed.


- Additional reboot edge case: `BOOT_COMPLETED` may not have run while the app package was force-stopped. Added a read-only `Settings.Global.BOOT_COUNT` comparison at foreground reschedule time, retaining the durable boot marker and only updating the last-seen boot count after missed-deadline reconciliation commits. The Kotlin harness simulates a boot-count change without invoking the boot receiver and verifies the overdue reminder is recorded as `missed`.


## 2026-12-20 — M008.1 final source verification and package preparation (checkpoint 029)

- Reran `tooling/verify_workspace.py`: **162/162 PASS**.
- Reran `tooling.test_package_source`: **7/7 PASS**.
- Reran Python AST parse: **3/3 PASS**; shell syntax for Gradle/bootstrap and both Kotlin facade scripts: **PASS**; `git diff --check`: **PASS**.
- Reran Kotlin microphone-service facade compile: **PASS**. Reran Kotlin reminder policy/scheduler harness: **9 policy + 52 lifecycle assertions PASS** against test-only Android/JSON facades.
- These checks are source-level/fake-platform checks only. The **156 Dart test declarations remain NOT RUN**. Pub resolution, Dart formatting/analyzer, Android SDK/AGP/APK, ADB, and realme runtime/boot/Doze tests remain NOT RUN because the required toolchains/device are absent.
- Preparing cumulative M008.1 source archive and independent extraction verification; no APK or handset acceptance is claimed.


## 2026-12-20 — M009/M010 source implementation and acceptance-tool hardening

- Extracted the reviewed M008.1 source baseline into a fresh workspace and initialized a new Git repository; the upstream source archive does not contain historical Git objects.
- M009: split the Windows build workflow from all ADB behavior. The build script now performs preflight, Pub lockfile gate, format, analyzer, full Dart tests, debug APK build, APK metadata/signature/alignment verification and detached APK checksum. ADB is optional for the build-only path.
- M009: added `tooling/acceptance_tools.py verify-apk`, which checks ZIP CRC, manifest and DEX presence, exact package ID, minSdk/targetSdk, APK signature, zip alignment and SHA-256.
- M010: added read-only-by-default realme USB discovery, exact serial selection when required, emulator/network/non-realme rejection, device diagnostics and serial omission from report. `--install` and `--launch` are separate explicit operations. Install re-verifies the APK; launch checks package path first.
- Added deterministic regression tests for APK verifier orchestration and fake ADB flows. Expanded coverage to exact serial selection and explicit install/no-install paths. One test initially exposed an incorrect test-side tuple slice; the assertion was corrected and all 17 tests passed.
- Fixed a CLI call-site bug discovered during review: default device discovery passed an unsupported `apk_path` argument to `run_device_acceptance`; removed it.
- Updated workspace assertions for the new M009/M010 workflows. The final checkpoint references remain intentionally failing until checkpoint 030 and state files are written.
- Not executed: PowerShell, Flutter, Dart, Pub, Gradle, Android Build-Tools, ADB or physical-device operations. Tool probes confirmed those executables/SDKs are absent; DNS for Google SDK hosts did not resolve.

## M009/M010 packaging acceptance addendum

- Committed source/tooling changes in `f41a4cd38c3cf86147705359d3ac9d1428923d6b`; recovery/status metadata checkpoint commit `cde187e`.
- Packaged 178 project files plus `SOURCE_ARCHIVE_MANIFEST.sha256` into a deterministic 179-entry ZIP. All embedded hashes, ZIP CRC, safe paths, executable metadata and detached SHA-256 sidecar passed.
- Fresh extraction passed workspace checks 166/166, Python acceptance tests 17/17 and packager tests 7/7. Kotlin microphone service facade compile passed. The fresh-extract reminder rule smoke passed 9 assertions; its full lifecycle rerun timed out. The full 9-rule + 52-lifecycle harness passed in the source workspace.
- No APK, Pub lockfile, Windows build, ADB connection or physical realme acceptance was produced.


## M010.1 — APK/device compatibility preflight and timeout hardening

- Inspected latest cumulative M009/M010 source archive and confirmed previous acceptance blockers from `.agent/STATE.md`, M009/M010 docs and checkpoint 030.
- Identified missing pre-install comparison between verified APK `minSdk`/native ABI metadata and the connected realme device API/ABI properties. Also identified `subprocess.TimeoutExpired` could escape the CLI's controlled error path.
- Added normalized APK ABI parsing, fail-closed API/minSdk and ABI intersection checks before `adb install`, and sanitized 180-second command timeout errors.
- Added seven new acceptance regressions (API/minSdk accept/reject, missing API, ABI match/mismatch/missing, pre-install refusal integration and timeout redaction) plus CLI ABI mismatch pre-install integration coverage; acceptance suite now 25 tests.
- Updated M010 documentation, README and recovery/checkpoint records.
- Verification: acceptance tests 25/25 PASS; workspace source checker 168/168 PASS. Remaining full-package checks and archive acceptance are recorded in checkpoint 031.

## 2026-12-21 — RMX3853 Pre-Install Audit & Diagnostic Variant
- Verified `app-release.apk` (SHA-256 `FC5E49E6...`, RSA-4096 v2+v3, 16 KB zipalign OK, `com.noryx.mobile`, `arm64-v8a`, `minSdk=26`, `targetSdk=35`, `compileSdk=37`).
- Audited merged `AndroidManifest.xml`: `BIND_ACCESSIBILITY_SERVICE` is strictly on `<service android:name="com.noryx.mobile.NoryxAccessibilityService">` (never `<uses-permission>`). Saved `APK_PREINSTALL_AUDIT.md` and `merged_AndroidManifest.xml`.
- Created isolated Gradle `buildType` `diagNoAccessibility` with `src/diagNoAccessibility/AndroidManifest.xml` (`tools:node="remove"` on `NoryxAccessibilityService` only; full source and `release` untouched).
- Built and verified `E:\noryx\NORYX_FINAL\artifacts\app-diagnostic-no-accessibility.apk` (SHA-256 `C5E8472B...`, identical signing cert/version/permissions; manifest diff confirmed ONLY `NoryxAccessibilityService` removed).
- Differential ADB install + full `logcat -b all -v threadtime` capture + `dumpsys device_policy` queued, waiting for user to accept USB debugging ("Always allow") on `e5faa267`.

## 2026-12-21 (Late) — GPU Telemetry, HTTPS Redirect Hardening & v2 Rebuild
- Verified live `rmx3853_v2_home.png` screenshot (`ef9dc04` installed on RMX3853, `COLD` launch `664 ms`, `Permissions` and `Models` buttons visible, zero crashes).
- Audited all `lib/features/` screens for `Scaffold` wrappers (only tab bodies `home_screen.dart` and `chat_screen.dart` omit one, as expected inside `NoryxShell`).
- Updated `recommended_model_catalog.dart` so `Qwen2.5 0.5B` is ordered first and `fitLabel()` mirrors `LocalRuntimePolicy`'s 20% (min 1.25 GiB) system reserve.
- Hardened `ModelStore.downloadGgufFromUrl()` to manually follow up to 6 redirects, rejecting any non-HTTPS redirect and rejecting `text/html` error pages before committing.
- Exposed public Android OpenGL ES version, Vulkan hardware level, and Vulkan compute flag in `MainActivity.kt`, `DeviceSnapshot`, and `ModelsScreen._resourceCard()`. Disclosed that `libggml-vulkan.so` is not bundled in `llama_flutter_android 0.2.6` (CPU-only).
- Passed `flutter analyze` (0 errors, 0 warnings, 25 info lints) and `flutter test` (`164/164`).
- Rebuilt and verified both `app-release.apk` (`E74888B4...`) and `app-diagnostic-no-accessibility.apk` (`DDEEA5EE...`), RSA-4096 v2+v3 signed, 16 KB `zipalign` OK.
