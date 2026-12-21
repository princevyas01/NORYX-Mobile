# NORYX Mobile development log

## 2026-12-19: Milestone 001

1. **Workspace provenance:** Inspected the mounted workspace and the user's Library. The two historical NORYX ZIPs described in the handoff were not supplied as current attachments and were not found in Library search/listing. No prior scaffold content was available to merge. A new source foundation was created without claiming preservation of the missing archive.
2. **Environment probe:** Java 21.0.12 and Git 2.47.3 are present. Flutter, Dart, Gradle, Android SDK and ADB are absent. DNS resolution for `storage.googleapis.com` failed in the execution container. No physical realme device is connected.
3. **Flutter architecture:** Created a Material 3 application shell, domain snapshot types, local SQLite repositories, settings/security/model/permission/diagnostic screens, deterministic action routing and an Android method-channel boundary.
4. **Android implementation:** Added the package-scoped Kotlin bridge, diagnostics, finite app launch allowlist, contact query, `ACTION_DIAL`, selected settings intents, accessibility service and reminder notification receiver.
5. **Security controls:** Calls require contact selection and a second explicit confirmation before opening the dialer. The app does not request `CALL_PHONE`. Gemini is reachable only from a user-selected button and a fresh consent dialog describing the exact task text. API key validation has a separate consent dialog. Voice functions remain disabled rather than simulated.
6. **Models:** Added user-driven model import, SHA-256 metadata and a GGUF inference adapter behind integrity and available-RAM gates. No weights are bundled and device compatibility is not certified.
7. **Recovery:** Added `.agent` state files, workspace verification script, Windows build/install script, device test plan, security notes and this project-level log.
8. **Verification:** Performed static structural checks only. XML, JSON, YAML, relative imports, Android permission boundary and Gradle checksum consistency were checked. Shell syntax of the Gradle bootstrap was checked with `sh -n`. `git diff --check` was checked after repository initialization. Flutter/Gradle commands and physical testing remain NOT RUN.

## Outstanding work

- Install the requested Flutter/Android toolchain and resolve the dependency graph.
- Run Dart formatter, analyzer and tests; fix every reported issue.
- Compile and install the debug APK on the physical handset.
- Inspect actual realme hardware before selecting voice/LLM models.
- Implement and calibrate a genuine local KWS/VAD/ASR/speaker-verification/TTS stack before enabling microphone use.
- Implement Gmail OAuth/API and complete routines/documents only after the platform permission and consent designs are specified and tested.


## 2026-12-19: Milestone 002, consent and model-import hardening

1. Added an injectable credential interface for Gemini service isolation in tests.
2. Persisted a distinct Gemini integration-enabled flag that defaults to false. Service methods refuse validation and generation while disabled and re-check immediately before dispatch. Key removal disables the integration first.
3. Preserved separate validation consent and per-generation exact-payload consent. Preflight storage errors now surface inside the chat UI.
4. Hardened model imports with leaf filename sanitization, reserved metadata/temp-name rejection, unique destination generation, `.part` staging, SHA-256 manifest recording and cleanup after failed imports.
5. Added regression-test source for network-disabled behavior, validation request shape, exact payload, grant replay, expiry, concurrent disable before dispatch and unsafe model filenames. These tests have not been executed.
6. Expanded dependency-free static checks to 23 assertions; all 23 pass. `git diff --check`, `sh -n android/gradlew`, and YAML/JSON parsing pass.
7. Flutter/Dart tests and formatting, Android compilation, APK build, ADB install and physical-device behavior remain NOT RUN because the toolchain and phone are unavailable.


## 2026-12-19: Milestones 003 and 004

See `.agent/WORKLOG.md` for detailed activity. Key deliverables: Flutter 3.50.1+/Dart 3.14+ toolchain constraint, Windows toolchain preflight, read-only realme device discovery script, and build/device acceptance documentation. Static structural checks: 28/28 PASS. Actual Flutter/Gradle build and ADB device data remain blocked by absent tools and DNS failure.


## 2026-12-19: deeper Milestone 003/004 review and correction pass

The detailed audit is recorded in `documentation/MILESTONE_003_004_REVIEW.md`. The latest source checker passes 33/33. Important corrections: explicit AGP 9 compatibility flags are now in `android/gradle.properties`; build preflight validates those properties; battery/thermal `dumpsys` captures are optional and cannot abort APK creation/install; device discovery insists on authorized USB ADB and marks GPU properties as hints only. The toolchain, PowerShell, Pub, Dart, Gradle and physical device operations remain unexecuted in this environment. No APK, lockfile or device report exists.


## 2026-12-19 / Milestone 005: local GGUF runtime foundation

- Inspected the existing GGUF adapter, model-store manifest verification, Android device telemetry bridge, Chat routing, Model Manager, app lifecycle callbacks and test architecture before modifying the runtime path.
- Added a bounded GGUF v2/v3 header parser. It extracts model identity, architecture/context/attention fields, declared license/repository data and dominant tensor type. It has hard limits for header size, metadata keys/counts, strings and arrays; rejects duplicate/NUL/empty keys, invalid booleans, incorrect captured-field types, high-bit uint64 values and truncated/out-of-range fields. Tensor descriptors and weight payloads are explicitly not parsed.
- Added model metadata value objects, dominant tensor-type labels and a guarded single-sequence F16 KV-cache estimate with dimensions/GQA/overflow rejection.
- Added a conservative local admission policy using Android physical RAM, available RAM, low-memory flag/threshold, ABI, thermal status, context metadata, estimated weights, KV cache and runtime overhead. Unknown/inconsistent readings fail closed. Documented that the estimate is a refusal heuristic, not a native allocation guarantee.
- Added secure on-device context/thread/token settings. CPU-only mode is forced; no model is selected or loaded by default. Model selection reads metadata only.
- Reworked local model loading/generation lifecycle: recheck model-store SHA-256, GGUF header and live device resources; serialize all native controller operations; cap generation output and duration; poll RAM/thermal every 8 seconds and after generation; unload after completion/failure/cancel. A timed-out native load retains ownership and blocks another controller until the original future settles.
- Added app-background and Android memory-pressure unload hooks. Android Kotlin telemetry now exposes `MemoryInfo.totalMem`, `availMem`, `lowMemory` and `threshold`. UI surfaces current physical/device resource values and memory admission warnings.
- Updated Chat routing so deterministic actions precede the selected local model. The LLM is text-only, is told it has no device tools, and cannot perform or claim native actions. No automatic cloud fallback was introduced.
- Exact-pinned `llama_flutter_android 0.2.6`; Vulkan remains disabled because package publisher/artifact and changelog evidence do not justify claiming GPU support for the target handset.
- Added 40 Dart fixture test cases for parser adversarial cases, KV estimation, RAM admission, invalid thresholds, thermal stops, thread limits and configuration clamping. Tests are written but not run.
- Fixed two static checker assertions after the first expanded run; the final checker passed **54/54**. Also parsed 7 Android XML files and 2 JSON state files, resolved 63 relative Dart imports, checked shell syntax and Gradle checksum references, and ran `git diff --check`.
- Tool availability remains unchanged: no Flutter/Dart, Android SDK, ADB, Gradle or PowerShell; no physical realme handset. Therefore Dart tests, dependency resolution, APK build, native model load/generation and device benchmarks were not run.
- Added `documentation/MILESTONE_005_LOCAL_RUNTIME.md` with design boundaries, formulas, lifecycle, dependency decision, test matrix and exact unresolved gates.


### Milestone 005 deeper review addendum

- Re-sampled Android RAM/thermal/ABI telemetry after disposing a previously resident model. The first admission remains a conservative precondition while the old model may occupy RAM; the second snapshot is used for final admission and thread selection. This removes a duplicate check that previously copied the same stale snapshot.
- Added native app-process bitness reporting via `android.os.Process.is64Bit()` and a fail-closed ARM64 policy. A handset's list of supported ABIs alone does not prove that this process is running 64-bit. Added regression coverage for a 32-bit app process on an arm64-capable device.
- Verified the plugin v0.2.6 Dart API signatures against pub.dev API reference: `loadModel`, `generateChat`, `stop`, `dispose`, and `ChatMessage(role, content)` match the current source integration. This is API-documentation verification only; package resolution and compiler checks remain blocked.
- Latest dependency-free workspace checker passes **57/57** assertions; 7 Android XML files, 2 project JSON files, pubspec YAML, 63 relative Dart imports, Gradle bootstrap shell syntax, checksum references, and `git diff --check` pass.
- Total source test declarations are **53** (41 new Milestone 005 + 12 existing regression tests), all still NOT RUN because Flutter/Dart are missing.


## 2026-12-19 / Milestone 005 precision and regression pass

- Corrected Android memory terminology after checking `ActivityManager.MemoryInfo`: `totalMem` is the amount of system memory accessible to the kernel, not an OEM virtual-RAM expansion or retail capacity field. The Model Manager now labels it `System RAM (kernel accessible)`. The model admission still relies on `totalMem`, `availMem`, `lowMemory` and `threshold`; it does not read Android `advertisedMem` or OEM expansion figures.
- Reconciled the `llama_flutter_android 0.2.6` evidence. The current changelog says Vulkan is built into the native `.so` and `detectGpu()` is available, and reports disposal/stream fixes. The uploader remains unverified on pub.dev. NORYX documents the claim accurately but keeps `gpuLayers=0` pending direct archive/ABI binary audit and real-device testing.
- Added a regression test that maps `general.file_type` values 0-18 using the GGUF dominant-file-type enum, plus a future/unknown value. Kept it distinct from the per-tensor `ggml_type` enum.
- Added a cancellation epoch recheck immediately before dispatching native `generateChat`, after asynchronous preflight and resource-monitor setup.
- Updated runtime, research, third-party notice, decision, model, test, and resume documentation. Renumbered milestone 005 decisions to avoid duplicated decision IDs.
- Latest checker result before this documentation-only pass: 62/62 PASS. A new static guard for kernel-accessible RAM versus OEM virtual/advertised RAM is being added; final run will be recorded below.
- Dart tests remain NOT RUN. No Flutter/Dart/Android SDK/ADB/PowerShell or handset is available here.


- Final review run: `python3 tooling/verify_workspace.py` **63/63 PASS**; `python3 -m py_compile tooling/verify_workspace.py` PASS; `sh -n android/gradlew` PASS; `git diff --check` PASS. Confirmed 42 + 12 = 54 Dart test declarations; tests are still NOT RUN.


## 2026-12-20 / Milestone 006 extended engineering review

- Re-read the KWS model pack parser/importer, static verifier, Dart worker, engine, VoiceService, Security Centre, Kotlin foreground service, EventChannel queue, manifest and prior milestone acceptance notes. Did not treat the initial M006 source status as sufficient without another failure-path review.
- Compared the KWS worker decode loop with the upstream sherpa Dart streaming example. Updated it to read/reset the keyword result immediately after each `decode()` while `isReady()` remains true, and to stop after the first positive keyword before consuming queued post-wake audio.
- Added a bounded three-second native-cleanup grace period when worker startup fails before the command port has been published; only then does the parent isolate force-kill a stuck worker.
- Fixed a shutdown race in Kotlin `AudioRecord.read()`: interruption caused by the owner intentionally stopping/releasing AudioRecord no longer emits a false `AUDIO_READ_FAILED` event after STOPPED. Genuine read failures while capture is still active remain errors.
- Fixed a Security Centre UI race where a keyword could be detected after the microphone started but before `arm()` completed; the expected fail-closed startup cancellation no longer overwrites the detection status.
- Corrected Android notification-permission semantics. Android 13+ does not require `POST_NOTIFICATIONS` solely to launch an FGS; NORYX intentionally imposes a stricter permission policy to keep the persistent drawer notification and Stop affordance visible. This is now explicit in source and user-facing documentation.
- Expanded the static checker with worker decode ordering, bounded startup cleanup, shutdown error suppression, notification policy semantics and detection-race checks.
- Updated the M006 technical documentation, cumulative delivery report, test report, project status and recovery documentation. Declared Dart suite remains 92 tests and was not executed.
- Flutter/Dart/Android SDK/ADB/PowerShell and a realme handset remain unavailable. No Dart compile, native compilation, APK, sherpa native load, KWS performance test or device test is claimed.
- First final-verifier attempt exposed a mistake in a newly added static assertion: it searched for `AudioRecord.read` while the Kotlin variable is `audioRecord`. Corrected the assertion to match the actual receiver and reran the entire checker; final result is 83/83 PASS. This was a checker-only failure, not a runtime failure.


## 2026-12-20 — M006 stop-path review repair

- Re-opened the M006 source and ran the source verifier. The first clean run exposed a brittle check spelling mismatch; while reviewing the actual implementation, identified a real native race: VoiceCaptureService could emit STOPPED after a bounded join even when AudioRecord's read thread remained alive.
- Changed VoiceCaptureService to retain the reader reference, release the AudioRecord at most once, and emit STOPPED only after the reader's `finally` path confirms exit. A start request is rejected if a prior reader is still alive. If an OEM driver never returns from read, no successful stop ACK is fabricated.
- Changed SherpaSpeechEngine to stop forwarding PCM immediately, retain EventChannel listening after an unconfirmed stop, wait for a delayed stop ACK even when `stopService()` returns false, and use an ACK generation counter to avoid missing a status event arriving while the MethodChannel call is pending. Re-arm remains blocked until a native ACK is observed.
- Corrected test inventory discovered during review: 7 model-store recovery tests and 6 voice lifecycle tests; the total is 95 (42 local-runtime + 12 existing regression + 41 M006). The prior reports incorrectly stated 92 because the last two test files had grown after the earlier count.
- Re-ran structural and packaging checks. Python source-packager tests: 6/6 PASS. Dart tests, Kotlin/Android build, AudioRecord runtime behavior and realme hardware behavior remain NOT RUN.

## 2026-12-20 — M006 stop-dispatch failure-path hardening

- Revisited the actual Kotlin stop path after the verifier exposed a stale comment match. Corrected the assertion and used the review to inspect the exceptional worker-creation path.
- Removed the fallback that could call `AudioRecord.stop()`/`release()` from Android's main thread if a stop daemon thread could not be started. The code now reports `AUDIO_STOP_DISPATCH_FAILED`, clears the one-shot dispatch flag for retry, retains the process-wide reader lease and withholds STOPPED.
- Extended correlated `requestStop` to resolve the retained old process-lease owner and retry its off-main stop procedure. This works without creating/starting a new Service. A stop ACK remains tied to actual reader-thread exit plus a release attempt.
- Added three source-contract checks for release-before-ACK ordering, explicit retry against the retained owner and no main-thread native-stop fallback. Final static verifier is **108/108 PASS**; package-source unit tests are **6/6 PASS**; Python AST parses are **3/3 PASS**.
- Updated M006 technical documentation and recovery state. Recorded a remaining technical debt item: AudioRecord buffer query/build/start still execute synchronously in the Service start callback and need a cancellable background-start state machine before production hardening.
- Dart test declarations remain 95 and are NOT RUN. Android/Kotlin build, APK, ADB, realme hardware and runtime microphone/KWS tests remain NOT RUN because their toolchains/device are unavailable.

## 2026-12-20 — M006 recovery and repository checkpoint

- Re-ran the expanded final checks after the stop-dispatch repair: **108/108** source assertions, **6/6** source-packager unit tests and **3/3** Python AST parses; XML/JSON/YAML/import-path/shell checks pass.
- Initialized a clean local `main` Git repository because the supplied project folder did not contain Git metadata. Root source baseline commit: `80f5a05eab0f642e93f699eb61e228562fb15df7`. This is a fresh snapshot, not reconstructed upstream history.
- Recorded checkpoint 014 and updated STATE, BUILD_STATE, RESUME, LAST_KNOWN_GOOD, test and delivery reports. The release ZIP will exclude `.git` and include the self-contained recovery state.
- A Git whitespace check was rerun with `core.whitespace=-blank-at-eol` to preserve intentional Markdown hard-break formatting while checking other whitespace issues.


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


## 2026-12-20 — M007 Action Security source implementation

- Recovered the user-provided M006 reviewed Flutter source archive and verified its detached SHA-256 before extraction. The incoming archive did not include `.git`; a local baseline was initialized from the extracted source.
- Followed `.agent/MASTER_PLAN.md` and implemented the numbered M007 Action Security work without modifying/recreating M001-M006 modules unnecessarily.
- Added caller principal and action capability policy. Deterministic router requests require a principal; only interactive UI is currently admitted. Voice/LLM/background/external sources and unimplemented high-consequence operations are denied.
- Added exact-target, two-minute, one-use call confirmation, candidate bounds/deduplication/normalization and `ACTION_DIAL` only.
- Added app-private mandatory pre-dispatch authorization audit events. Audit payloads omit command text, contact names, phone numbers, note bodies, queries and screen text.
- Wired route lifecycle notifications so the KWS diagnostic is asked to stop when Security Centre is covered, popped or app backgrounded.
- Added 24 M007 Dart test declarations (11 policy + 13 router/audit), including an audit-write failure revocation test and oversized call-query rejection test. Flutter/Dart are not available, so these remain NOT RUN.
- Production voice actions remain disabled. Speaker verification, session-bound grants and BiometricPrompt are not implemented.


## 2026-12-20 — M007 policy and Android bridge hardening

- Converted UI action permission into a closed seven-capability allowlist. Unknown/future enum values now default to denied rather than inheriting UI authority.
- Fixed a chat-screen disposal edge case: cancelling a pending call after the chat route is removed no longer attempts a state update on an unmounted widget.
- Tightened Android-side defence in depth: contact lookup enforces the same 160-character maximum as Dart; native `ACTION_DIAL` accepts only normalized 6–15 digit phone numbers, aligned with challenge validation.
- Expanded the router audit tests to cover real contact-name query privacy, audit failure revoking the pending challenge, and overlong query rejection. Policy suite now has 11 declarations; router/audit suite has 13 declarations.
- Re-ran the workspace source checker after adding native guards: **136/136 PASS**. The 7 packager tests, 3 Python AST parses, 7 Android XML parses, 2 JSON parses, pubspec YAML syntax, 74 relative import checks, shell checks, Kotlin M006 facade compile and `git diff --check` also passed. Flutter/Dart and Android SDK builds remain unavailable.

## 2026-12-20 — M007 confirmation-label hardening follow-up

- Sanitized contact labels rendered in the call approval UI by removing control and bidi override/isolate characters, collapsing whitespace, and enforcing bounded label lengths. Stabilized the selected contact in a final local for async dialog capture.
- Added two action-policy tests. Current declared inventory is 13 M007 policy + 13 router/audit tests, 121 total with earlier M006 tests; none have been executed because Flutter/Dart is unavailable.
- Current structural source checker is **138/138 PASS**. Package/fresh-extraction gate remains pending.

## 2026-12-20 — M007.1 audit-journal reliability hardening

Rechecked the current M007 repository and archive, then reviewed the pre-dispatch audit boundary. The previous journal used append writes without an explicit in-process serialization queue and allowed unbounded log growth. Added serialized append/read operations, fail-closed per-event size validation, a bounded active JSONL log with one previous segment, and bounded recent-log reads. Added injectable filesystem root for tests and seven Dart regression test declarations. Static verification now passes 141/141 workspace assertions and 7/7 source-packager tests. Flutter/Dart execution and device acceptance remain blocked by missing tools and handset. No product capability was enabled.

Follow-up: legacy unbounded journals are compacted to complete bounded records during rotation, and recent reads use bounded tail bytes to avoid loading an old oversized log in full. Added one migration regression test. Final static checker reached 142/142.

Final review added interrupted-tail isolation before subsequent audit appends and filters malformed/incomplete diagnostic records. Legacy oversized logs are retained only as complete bounded records. Eight journal tests are now declared; 129 total Dart tests are NOT RUN.


## 2026-12-20 — M007.1 best-effort diagnostic boundary and final static pass

- A second review found `RuntimeJournal.record` was described as best-effort but propagated write failures. This could make a completed model import or other non-security operation appear failed because its diagnostic event could not be persisted. Changed `record` to swallow non-security diagnostic errors while retaining `recordRequired` as the fail-closed security API.
- Added a regression declaration proving oversized diagnostic writes do not fail the user operation and that a later mandatory audit write still succeeds. Corrected the legacy migration test fixture to use the actual `{at,event,details}` JSONL schema so the readback test exercises the production filter instead of an invalid fixture.
- M007.1 now adds nine Dart regression declarations; overall source test inventory is 130 (95 earlier/M006 + 26 M007 + 9 M007.1). All Dart declarations remain NOT RUN because Flutter/Dart are unavailable.
- Re-ran the workspace checker, Python packager suite, Python AST, Android XML, project JSON, YAML syntax, relative import-path inventory, Kotlin M006 facade syntax compile, shell syntax and Git whitespace check. See the final `TEST_REPORT.md` for precise results.
- Next: package M007.1, verify the ZIP CRC/internal manifest/all file hashes/exclusions/executable modes/detached sidecar, extract into a fresh directory and re-run static checks. Then save a clean Git checkpoint. Windows Flutter/Android/realme validation remains the next hard gate before M008.


## 2026-12-20 — M007.2 Gemini consent boundedness and privacy hardening

- Recovered the accepted M007.1 checkpoint 023 source ZIP and independently rechecked its detached SHA-256, ZIP CRC, unique entries, exact manifest coverage and all 152 archived-file hashes before modifying it.
- Reviewed the Gemini consent path. Found that the replay-ID set grew without bound for the lifetime of the service, consent payload/task ID/reason values had no explicit limits, and runtime journal events retained a user-controlled consent reason and task ID.
- Replaced the replay set with an expiry-aware insertion-ordered map, capped at 512 live IDs. The registry prunes expired entries and refuses new cloud calls when saturated rather than evicting an ID that may still be valid.
- Added 128-character task ID validation, a 64 KiB UTF-8 prompt cap, and a 240-character explanation cap before HTTP dispatch.
- Removed task ID, user-provided consent reason and prompt content from journal metadata. Approval diagnostics now record only the selected model and encoded payload byte count.
- Injected `RuntimeJournal` and a clock into `GeminiService` to support deterministic local testing.
- Added three Dart regression test declarations. Total declared suite is now 134; all remain NOT RUN because Flutter/Dart are unavailable.
- Updated workspace assertions and project/recovery/test/delivery documentation.
- Initial M007.2 static checker: 144/144 PASS; source packager suite: 7/7 PASS. Additional source/format/integrity checks and clean-extraction release verification were then in progress.


## 2026-12-20 — M007.2 final test-fixture and replay-capacity review

- Added exact-at-limit acceptance coverage for a 128-character consent ID, 64 KiB UTF-8 prompt and 240-character reason.
- Added a saturation regression that fills the 512-entry replay registry, proves overflow fails closed and proves a still-live consumed ID was not evicted; the registry becomes usable again after grant expiry.
- Corrected five invalid Python-style string repetition expressions in the M007.1 journal and M007.2 state tests using `List<String>.filled(...).join()`. This was found during source review; Dart tests have not been run, so no Dart compilation claim is made.
- Added a source-checker assertion for the invalid repetition form; advanced total declared Dart test inventory from 134 to 137.
- Added `documentation/MILESTONE_0072_CLOUD_CONSENT.md` and checkpoint 024 recovery records.
- Final source checker and archive integrity/clean-extraction results are recorded in `TEST_RESULTS.md`; packager suite remains 7/7. Full Dart suite and Android/realme gates remain NOT RUN.


## 2026-12-20 — M007.2 cross-instance replay review

- Found that Chat and Settings each construct a separate `GeminiService`. An instance-local replay map would allow the same consent ID to be submitted through another service object in the same process.
- Moved the replay map into `GeminiConsentReplayRegistry.shared`; all default service instances now share the same 512-entry expiry-aware guard. Test construction supports injecting isolated registries.
- Added a cross-instance replay regression. The total declared Dart suite is now **137**, and remains NOT RUN because Flutter/Dart are unavailable.
- Source checker verifies default shared-registry wiring; the final source archive will include this correction and its recovery records.


## 2026-12-20 — M007.3 cloud metadata consent and response-boundary hardening

- Added a distinct `GeminiValidationConsent`; Models API key validation is now service-gated by a fresh, expiring, one-use approval and uses the same app-wide replay registry as generation, with a validation-specific ID namespace.
- Trimmed saved API keys; added control-character and 512-character bounds. Capped model URL path segments at 128 characters.
- Converted Gemini Models and generateContent calls to `Client.send` plus bounded streamed body reads: 256 KiB Models response, 1 MiB generation response and 32 KiB error response. Stream processing has an overall deadline and cancels when the response exceeds the ceiling or times out.
- Added eight Dart regression declarations. Total inventory is now 145, all NOT RUN.
- Source checker updated to enforce the new service boundary and current test counts. Source check: 148/148; packager tests 7/7; structural checks and Kotlin test-facade compile pass. No Dart SDK, Flutter SDK, Android SDK, ADB or physical realme device is available, so no Dart tests/build/device tests are claimed.


## M007.3 source archive acceptance

Cumulative package `NORYX_MOBILE_FLUTTER_MILESTONE_0073_CLOUD_HTTP_BOUNDARY.zip` was independently checked and extracted into a fresh directory. The final archive contains 157 entries (156 project files + the internal SHA-256 manifest), 156/156 manifest digests match, ZIP CRC passes, paths are unique and traversal-safe, POSIX executable bits are preserved on `android/gradlew` and `tooling/check_kotlin_service_syntax.sh`, and the detached `.zip.sha256` sidecar matches the archive. The extracted copy passes the workspace source-contract checker **150/150**, packager tests **7/7**, shell syntax, Kotlin test-facade compile, Python AST 3/3, Android XML 7/7, JSON/YAML syntax, and 74/74 relative Dart imports.

This is source-package acceptance only. All 145 Dart tests remain NOT RUN; no Pub resolution, `dart format`, `flutter analyze`, Android APK, ADB installation or physical realme test has been performed.

## M007.4 — cancellable HTTP dispatch

Gemini metadata validation and generation now use `AbortableRequest`, disable automatic redirects, and share a single deadline across response headers and body processing. Timeout/oversize/stream-processing failures signal cancellation. Two regression declarations added; total declared Dart suite is 147, still NOT RUN. See `documentation/MILESTONE_0074_CANCELLABLE_HTTP.md`.


M007.4 source review correction: updated the cancellation comments and records to state precisely that the abort trigger is signaled for active request/stream-processing failures. JSON decoding occurs only after the response stream has been completely consumed, so it does not claim a live network cancellation at that point.

M007.4 final source checks after creating checkpoint 026: workspace checker **153/153 PASS**; packager unit tests **7/7 PASS**. Python AST **3/3**, Android XML **7/7**, project JSON **2/2**, YAML **2/2**, relative imports **74/74**, shell syntax and Kotlin test-facade compile passed. All 147 Dart declarations remain NOT RUN.


## 2026-12-20 — M008.1 durable reminder recovery

Implemented local reminder reboot/process-recovery source: bounded native ledger, `BOOT_COMPLETED` receiver that restores reminders only, inexact `setAndAllowWhileIdle`, due-while-powered-off missed state, normal resume re-arm, SQLite scheduled-row reconciliation, notification-post-before-terminal-commit, stable notification identity and explicit notification-disabled state. Added nine Dart tests (NOT RUN) and a Kotlin fake-platform scheduler/receiver smoke harness (9 rules + 29 lifecycle assertions PASS). Actual Android/Flutter build and handset behavior remain unverified.


## 2026-12-20 — M008.1 durable reminder recovery hardening

The second M008.1 review fixed native terminal-capacity validation and made native status transitions durable before alarm cancellation. A boot-recovery marker persists when a full terminal ledger prevents overdue-at-boot classification; Reminders screen reconciliation syncs old outcomes, retries boot recovery, then updates SQLite. Cancelled SQLite records are swept in bounded batches to remove orphaned native alarms after ambiguous channel failures. Malformed or oversized native ledgers now fail closed rather than silently dropping records. The notification receiver catches operational failures and leaves pending records retryable. Foreground recovery also reads `Settings.Global.BOOT_COUNT` to detect reboot when BOOT_COMPLETED was suppressed for a force-stopped package. Kotlin fake-facade harness: 9 policy + 48 scheduler/receiver assertions PASS; these are not Android framework or real-device tests. Dart 156 declarations remain NOT RUN; APK/ADB/device tests remain NOT RUN.


## 2026-12-20 — M008.1 cumulative source archive acceptance

- Packaged the complete M008.1 source as `NORYX_MOBILE_FLUTTER_MILESTONE_0081_REMINDER_RECOVERY.zip` (174 entries: 173 project files plus internal SHA-256 manifest).
- Verified ZIP CRC, unique traversal-safe paths, symlink exclusion, exact manifest coverage, 173/173 file hashes, detached SHA-256 sidecar and executable metadata.
- Extracted to a fresh directory and byte-compared all 173 source files. The extracted workspace passed static checker 162/162, packaging tests 7/7, shell syntax, Kotlin microphone-service facade compile and Kotlin reminder facade harness (9 policy + 52 lifecycle assertions).
- Dart 156 tests, Pub, Dart formatter/analyzer, Android SDK/AGP/APK, ADB and physical realme acceptance remain NOT RUN.


## 2026-12-20 — M009/M010

Implemented a build-only Windows Flutter pipeline and an independent APK verifier, then separated the physical-device acceptance step into a safe read-only-by-default realme USB runner. The device runner rejects emulator/network/non-realme/ambiguous targets, omits serials, and requires explicit install/launch flags. APK installation is gated on metadata/signature/alignment verification and launch is gated on package-path confirmation. Added 17 fake-tool/fake-ADB tests. See `.agent/checkpoints/checkpoint_030.md`.

Actual PowerShell/Flutter/Pub/Dart/Gradle/Android SDK/ADB/device operations remain NOT RUN due missing tools and hardware.


## M010.1 — 2026-12-20

Implemented pre-install APK/device compatibility checks for minSdk/API and native ABIs, plus sanitized native-command timeout handling. Added regression coverage and updated docs. Acceptance tests 25/25 PASS; source checker 168/168 PASS. Actual Windows build and physical realme acceptance remain NOT RUN.
