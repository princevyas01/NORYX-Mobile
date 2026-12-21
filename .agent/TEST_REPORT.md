# NORYX Mobile test and verification report — current at M009/M010

**Current source stage:** M009 build-pipeline tooling + M010 physical-device acceptance tooling implemented. M008.1 remains the latest product-feature source slice. Runtime/build acceptance is NOT VERIFIED.

## M009/M010 source checks (2026-12-20)

| Check | Result | Evidence boundary |
|---|---:|---|
| `python3 -B tooling/verify_workspace.py` | **166/166 PASS** | Source-contract and file-structure assertions only. |
| `python3 -B -m unittest tooling.test_acceptance_tools -v` | **17/17 PASS** | Synthetic APK ZIPs and mocked Build-Tools/ADB; no Android device. |
| `python3 -B -m unittest tooling.test_package_source -v` | **7/7 PASS** | Archive filtering, reproducibility, executable mode, manifest and ZIP integrity. |
| Python source AST/compile | **PASS** | Python syntax only, not PowerShell or Flutter. |
| Android XML | **7/7 PASS** | XML well-formedness only; no AAPT/resource linking. |
| JSON and YAML syntax | **PASS** | Syntax only; no Gradle or Pub dependency resolution. |
| Relative Dart imports | **74/74 resolved** | File existence only; not Dart analysis/type-checking. |
| `bash -n` Gradle and Kotlin helper scripts | **PASS** | Shell syntax only. |
| Kotlin microphone service facade compile | **PASS** | Test-only Android/Flutter facades, not Android SDK/AGP. |
| Kotlin reminder harness | **9 policy + 52 lifecycle assertions PASS** | Test-only Android/JSON facades, not Android runtime. |
| ZIP/source archive | **pending at report creation** | Final package CRC, internal hashes, fresh extraction and detached checksum recorded after package build. |
| PowerShell parser/runtime | **NOT RUN** | PowerShell absent. |
| Flutter Pub / `pubspec.lock` | **NOT RUN** | Flutter absent; no lockfile generated. |
| `dart format`, `flutter analyze`, all **156 declared Dart tests** | **NOT RUN** | Dart/Flutter absent. |
| Android Gradle build / APK / real APK signature audit | **NOT RUN** | Android SDK/Gradle absent. |
| ADB discovery/install/launch and physical realme tests | **NOT RUN** | ADB and physical handset absent. |

M009 deliberately makes APK build separate from device installation. M010 defaults to read-only diagnostics and makes install/launch explicit; mocked tests validate the decision logic only. No APK or device acceptance is claimed.

---

# NORYX Mobile test and verification report — M007.1 audit-journal hardening

**Current milestone:** 007, Action Security. M006 remains the preceding source milestone.
**Status:** M007 and M007.1 checkpoint 023 source ZIPs accepted after independent clean extraction. All 137 declared Dart tests, Flutter analysis, Android build, runtime and physical device acceptance remain NOT VERIFIED.

## M007.1 executed checks (source-only)

| Command/check | Result | Evidence boundary |
|---|---:|---|
| `python3 -B tooling/verify_workspace.py` | **143/143 PASS** | Source-contract and repository structure assertions only. |
| `PYTHONDONTWRITEBYTECODE=1 python3 -B -m unittest tooling.test_package_source -v` | **7/7 PASS** | Archive filtering, symlink/secret/model exclusions, reproducibility, executable mode preservation, embedded SHA manifest, ZIP CRC. |
| Python `ast.parse` | **3/3 PASS** | All Python tooling source parses. |
| Android XML parse | **7/7 PASS** | XML well-formedness; no Android resource linking. |
| JSON parse | **2/2 PASS** | Root and `.agent` state JSON. |
| Pubspec YAML parse | **PASS** | Syntax only; no dependency solver. |
| Relative Dart imports | **74/74 resolved** | File-existence only; no Dart analyzer/type check. |
| `sh -n android/gradlew` and `sh -n tooling/check_kotlin_service_syntax.sh` | **PASS** | Shell syntax only. |
| `./tooling/check_kotlin_service_syntax.sh` | **PASS** | Kotlin 1.9.0 compiled `VoiceCaptureService.kt` and `VoiceAudioStream.kt` against explicit test-only Android/Flutter API facades. This is not Android SDK/AGP/device compilation. |
| `git diff --check` | **PASS** | No whitespace errors in the current working diff. |
| M007/M007.1 Dart test declarations | **36 declared, NOT RUN** | 13 action-policy + 13 router/audit + 10 bounded-journal cases; Flutter/Dart unavailable. |
| Final M007 source archive | **PASS** | 148 ZIP entries (147 project files + internal manifest); ZIP CRC, unique paths, exact manifest coverage, all 147 file SHA-256 digests, secret/model/build exclusions, POSIX executable modes, detached sidecar and clean extraction independently verified. Extracted workspace checker 138/138 and packager tests 7/7 passed. |

The workspace checker and static checks do not compile/type-check Dart. The Kotlin facade check only covers the two M006 Kotlin microphone source files and is not a full Android build.

## M006 archive acceptance (historical checkpoint 019)

- Archive inventory at the M006 gate: **142 ZIP entries**, comprising **141 project files** and `SOURCE_ARCHIVE_MANIFEST.sha256`.
- M006 extracted workspace checker: **125/125 PASS**; relative Dart imports at that point were **71/71**.
- M006 extracted source packager tests: **7/7 PASS**.
- M006 extracted Kotlin facade compile and shell checks: **PASS**.
- M006 ZIP CRC, inventory, internal manifest coverage, 141 file hashes, exclusions, executable modes and detached sidecar: **PASS**.
- This is historical M006 evidence. It is not evidence that the current M007 package was built or device-tested.

## Dart test inventory: 95 declared, NOT RUN

| File | Declared cases |
|---|---:|
| `test/local_runtime_test.dart` | 42 |
| `test/noryx_state_test.dart` | 12 |
| `test/model_store_recovery_test.dart` | 7 |
| `test/voice_service_test.dart` | 6 |
| `test/voice_audio_frame_test.dart` | 5 |
| `test/kws_model_pack_test.dart` | 18 |
| `test/kws_runtime_policy_test.dart` | 5 |
| **Total** | **95** |

`flutter test` was not run. The ONNX fixture bytes are placeholders for manifest/bounds/path/recovery tests; they are not executable model graphs.

## M006 native lifecycle changes reviewed

- All `AudioRecord` hardware calls stay off the Service main thread. The capture owner performs `getMinBufferSize`, builder construction, `startRecording`, blocking `read` and guarded `release`; stop attempts use the separate `NORYX-AudioStop` daemon, with a final capture-owner stop attempt after that worker settles when required.
- A process-wide reservation owns the Service, immutable owner capture ID and reader `Thread` before that thread is started. A replacement reader is refused while that reservation is live.
- Start cancellation is checked after minimum-buffer query, recorder construction and recording start.
- Stop dispatch is off-main. The capture owner performs the single release attempt; a watcher joins the exact reader off-main and only then completes the reservation and correlated STOPPED events.
- The foreground notification remains visible and changes to a stopping state while a reader remains live. It is removed only after the exact reader is no longer alive and its release path has run.
- Stop-worker dispatch failure emits `AUDIO_STOP_DISPATCH_FAILED`, retains the reservation and does not claim STOPPED. A later explicit stop can retry against the retained owner.
- The capture-owner finalizer attempts guarded release even if recorder-state inspection/stop exits via a non-`Exception` throwable; a deeper `finally` schedules the reader-exit watcher even if release or notification update fails.
- Pending waiter IDs are snapshotted under the process-reader lock. A new start to a service already draining first sweeps an already-dead lease before registering a new waiter. Re-arm remains blocked while a reader is live.
- EventChannel cancellation and Activity destruction use the reader-safe stop path. A pending START cancelled before a reader is reserved is settled and its late intent is rejected.
- Dart coalesces concurrent stop operations, disables PCM forwarding immediately, retains the EventChannel while the native stop is uncertain and refuses re-arm until a matching STOPPED event arrives.

## Limits and failure semantics

The native STOPPED event means the matching reader thread exited and the code attempted its guarded `AudioRecord.release()` call. It is not proof that every buggy OEM driver released all hardware resources. If an OEM call blocks indefinitely, NORYX intentionally remains in a visible stopping/uncertain state and refuses another capture rather than claiming success. The process may still be killed by Android; real process-death recovery must be observed on the handset.

## Not run: missing toolchain/device

- `flutter pub get`; `pubspec.lock` does not exist.
- `dart format .`, `flutter analyze`, `flutter test`.
- Android Gradle/Kotlin compilation, AAPT/resource linking, `flutter build apk --debug`.
- PowerShell syntax and execution for Windows scripts.
- ADB device discovery, APK install/launch/logcat.
- Resolved sherpa AAR/ABI `.so` audit or actual `KeywordSpotter` construction.
- Executable ONNX graph load and positive/negative wake phrase trials.
- AudioRecord blocked-read, startup-cancellation, worker-dispatch-failure/retry, stop/re-arm, consumer detach, Activity/engine recreation, process death or notification Stop instrumentation.
- Exact realme CPU/RAM/thermal/battery/latency/false-accept/false-reject measurements.

No APK, Pub lockfile, KWS model weights, physical-device report or benchmark is included.

## Acceptance conclusion

M006 has a user-started, source-implemented KWS diagnostic and a source-reviewed, fail-closed AudioRecord lifecycle. It is not build-verified, runtime-verified or device-verified. Owner authentication is unavailable, `VoiceAuthService.isOperational` remains false and production voice commands remain disabled. The next acceptance gate is Windows dependency resolution/build plus physical realme instrumentation.


## M007 Action Security source changes

- Explicit principals/capabilities; only interactive UI currently allowed; voice, LLM, background and external callers denied.
- Closed UI capability allowlist: only seven reviewed deterministic actions are allowed. Message/email/payment/deletion/security-setting and any future capability not added to the allowlist are denied.
- Exact-target call challenge with two-minute expiry, one-use consumption, candidate/pending limits, normalized phone number and `ACTION_DIAL` handoff only.
- App-private `RuntimeJournal.recordRequired` authorization event before dispatch; action is blocked if mandatory audit setup/write fails. Audit details omit raw query, contact/name, number, note body and screen text. Post-dispatch outcome logging is best-effort.
- Security Centre KWS diagnostic now receives route/app lifecycle stop signals. Native contact lookup is limited to 160 characters and native dialer accepts only the 6–15 digit normalized number form.
- `test/action_security_test.dart`: 13 test declarations, NOT RUN.
- `test/action_router_security_test.dart`: 13 test declarations, NOT RUN.
- Total declared source tests: 131, NOT RUN because Flutter/Dart are unavailable.

The original M007 ZIP is `NORYX_MOBILE_FLUTTER_MILESTONE_007_ACTION_SECURITY.zip` with a detached sibling `.sha256` sidecar. It contains source/docs/tests and excludes model weights, secrets, generated binaries, nested archives and Git history. The updated M007.1 package is a separate artifact and must be accepted independently.

The action policy is application-layer only. A principal enum is not an authenticated identity; `verifiedVoiceSession` remains denied. Android biometric integration, authenticated voice-session grants and tamper-proof audit storage are not implemented.


## M007.1 audit-journal reliability hardening

- `RuntimeJournal` now serializes appends and readback via one recoverable FIFO operation chain. A failed write is returned to the requesting caller but does not poison later queue entries.
- Each encoded event is limited to 8 KiB and event names to 80 characters; mandatory write validation failures propagate and block pre-dispatch action execution.
- The active app-private JSONL file rotates at 256 KiB to one previous segment. `readRecent` serializes with writes and caps retrieval at 500 lines (150 by default).
- Nine new Dart test declarations cover fail-closed pre-initialization, concurrent writes, oversized record refusal/queue recovery, rotation, bounded readback, legacy-log migration, interrupted-tail recovery, invalid-event recovery and best-effort diagnostic failure. They are NOT RUN.
- This is bounded operational logging, not encrypted or tamper-proof audit storage.
- Latest source-only checks: workspace checker **143/143 PASS**, packager tests **7/7 PASS**, Python AST **3/3 PASS**, Kotlin M006 facade compile **PASS**, shell checks **PASS**, `git diff --check` **PASS**.
- Current total: **137 Dart test declarations, NOT RUN**. Flutter format/analyze/test, Pub resolution, Gradle/APK build and realme acceptance remain blocked by missing toolchain/device.


## M007.1 final source archive acceptance

- Reviewed M007.1 incoming ZIP checksum against detached sidecar: PASS.
- ZIP CRC, unique paths, exact internal manifest coverage and 149/149 per-file SHA-256: PASS.
- POSIX executable metadata: `android/gradlew` and Kotlin syntax helper are `0755`.
- Independent clean extraction: 150 files; all extracted bytes match the archive.
- Extracted workspace source checker: 143/143 PASS.
- Extracted packager tests: 7/7 PASS. Python AST 3/3; Android XML 7/7; JSON 2/2; Pubspec YAML syntax; relative Dart paths 74/74; shell syntax and Kotlin M006 facade compile PASS.
- Dart tests: 131 declared, NOT RUN. Flutter/Dart, Pub, Android SDK/AGP, APK, ADB and physical-device acceptance remain NOT RUN.


## Checkpoint 023 source review follow-up

The bounded legacy-log tail reader now distinguishes a partial first record from a byte window that begins exactly at a record boundary. A new tenth M007.1 Dart regression declaration protects the aligned-window case. The source checker was updated to enforce this behavior. These edits require the checkpoint 023 archive to be regenerated and accepted independently; all ten M007.1 tests are NOT RUN.


## Checkpoint 023 final source ZIP acceptance

- Final artifact: `NORYX_MOBILE_FLUTTER_MILESTONE_0071_AUDIT_JOURNAL.zip` with detached `.sha256` sidecar.
- ZIP contains 153 entries: 152 project files and `SOURCE_ARCHIVE_MANIFEST.sha256`.
- ZIP CRC, unique paths, exact manifest coverage, 152/152 per-file SHA-256 digests, source-only exclusion rules, executable metadata and detached archive SHA-256 passed.
- Independently extracted 153 files. Every extracted file was byte-compared with the corresponding ZIP entry.
- Fresh extracted workspace checker: 143/143 PASS. Packager suite: 7/7 PASS. Python AST 3/3; Android XML 7/7; JSON 2/2; Pubspec YAML syntax; relative imports 74/74; shell syntax PASS; Kotlin M006 test-facade compile PASS.
- Dart tests: 131 declared, NOT RUN. Flutter/Pub/analyzer, Android SDK/AGP, APK, ADB and physical realme acceptance remain NOT RUN.


## M007.2 cloud-consent hardening checks

- Workspace source-contract assertions: **144/144 PASS**.
- Source packager unit tests: **7/7 PASS**.
- Initially added three Gemini test declarations for 128-character task ID limits, 64 KiB UTF-8 payload limits, 240-character reason limits, journal omission of task IDs/reasons/prompts and expiry-aware replay cleanup.
- Updated total declared Dart tests: **137, NOT RUN**.
- Python AST, Android XML, project JSON, YAML syntax, relative Dart import paths, shell syntax, Kotlin M006 facade compile, ZIP CRC/manifest/hash/mode/sidecar/clean-extraction results are recorded in the M007.2 checkpoint after final execution.
- Flutter/Dart, Pub dependency resolution, analyzer, Dart tests, Android SDK/Gradle/APK, ADB and realme device validation remain NOT RUN.


## M007.2 final test-fixture review

The Dart test inventory is now 137 declarations: 95 M006/earlier, 26 M007, ten M007.1 journal and six M007.2 Gemini consent tests. Five invalid Python-style string repetition expressions in Dart fixture values were replaced with `List<String>.filled(...).join()`. The workspace checker now fails if that invalid pattern is reintroduced. The 137 Dart tests remain NOT RUN because Flutter/Dart are unavailable. Static source checker and Python packager tests are source/tooling checks, not Dart test execution.


## M007.3 cloud metadata-consent and bounded HTTP boundary

- `validateKeyAndListModels` requires a distinct fresh `GeminiValidationConsent`. The Settings UI issues it only after the user approves the Models API validation dialog; the service checks the ID/time and consumes it through the shared app-wide replay registry before asynchronous work.
- API keys are trimmed and restricted to 20-512 visible ASCII characters. Model IDs are capped at 128 chars.
- Requests use `Client.send` and streamed response reading; Models API success body 256 KiB, generation success body 1 MiB, error body drain 32 KiB; body reads use 20s/60s deadlines and cancel on timeout/overflow.
- Eight Dart regression declarations cover cross-service validation replay, expiry/malformed grant, key hygiene, model length, oversized metadata/generation bodies, chunked no-Content-Length overflow and error-body privacy.
- Total declared Dart tests: **145, NOT RUN**. Flutter/Dart are absent; no Dart format/analyzer/test, Pub resolve, Android APK, ADB install or handset execution is claimed.
- Static workspace checker: **150/150 PASS**. Source packager tests: **7/7 PASS**. Kotlin microphone service/stream test-facade compilation: PASS, explicitly not Android SDK/AGP validation. Final archive acceptance is recorded in checkpoint 025.


## M007.3 source archive acceptance

Cumulative package `NORYX_MOBILE_FLUTTER_MILESTONE_0073_CLOUD_HTTP_BOUNDARY.zip` was independently checked and extracted into a fresh directory. The final archive contains 157 entries (156 project files + the internal SHA-256 manifest), 156/156 manifest digests match, ZIP CRC passes, paths are unique and traversal-safe, POSIX executable bits are preserved on `android/gradlew` and `tooling/check_kotlin_service_syntax.sh`, and the detached `.zip.sha256` sidecar matches the archive. The extracted copy passes the workspace source-contract checker **150/150**, packager tests **7/7**, shell syntax, Kotlin test-facade compile, Python AST 3/3, Android XML 7/7, JSON/YAML syntax, and 74/74 relative Dart imports.

This is source-package acceptance only. All 145 Dart tests remain NOT RUN; no Pub resolution, `dart format`, `flutter analyze`, Android APK, ADB installation or physical realme test has been performed.

## M007.4 source checks

- Workspace source-contract assertions: pending final verification run.
- Packager unit tests: pending final verification run.
- Two M007.4 Dart regression tests added; total declaration inventory: 147. Dart tests remain NOT RUN.
- HTTP requests now use abortable `package:http` requests, explicitly disable redirects, and use a single request/response deadline. Native IOClient abort behavior is based on the pinned package's documented API; no actual Android request was run here.


## M007.4 verification update

- Workspace source-contract assertions: **153/153 PASS**.
- Source packager unit tests: **7/7 PASS**.
- Python AST: **3/3 PASS**; Android XML: **7/7 PASS**; project JSON: **2/2 PASS**; YAML syntax: **2/2 PASS**; relative Dart imports: **74/74 resolved**.
- Shell syntax checks: PASS. Kotlin service/stream sources compile against test-only Android/Flutter facades only; this is not an Android SDK build.
- Dart declaration inventory: **147, NOT RUN**. Pub resolution, Dart formatting/analyzer, Android build/APK, ADB install and physical realme tests remain NOT RUN.
- M007.4 cumulative source archive acceptance is complete after clean extraction; see the final acceptance section below.


## M007.4 cumulative source archive acceptance

- Archive `NORYX_MOBILE_FLUTTER_MILESTONE_0074_CANCELLABLE_HTTP.zip`: **159 ZIP entries** (158 project files plus SHA-256 manifest).
- ZIP CRC, unique/traversal-safe paths, symlink exclusion, exact internal manifest coverage, **158/158 file hashes**, executable modes for `android/gradlew` and `tooling/check_kotlin_service_syntax.sh`, detached sidecar and fresh extraction: **PASS**.
- Clean-extracted source checker: **153/153 PASS**. Packager tests: **7/7 PASS**. Python AST: **3/3**, XML: **7/7**, JSON: **2/2**, YAML: **2/2**, relative imports: **74/74**, shell syntax and Kotlin test-facade compile: **PASS**.
- Dart tests: **147 declared, NOT RUN**. Pub resolution, Dart format/analyzer, Android build/APK, ADB and physical realme tests remain NOT RUN.


## M008.1 durable reminder recovery — source-only verification

| Check | Result | Evidence boundary |
|---|---:|---|
| `python3 -B tooling/verify_workspace.py` | Pending final run | Static source-contract assertions only. |
| `PYTHONDONTWRITEBYTECODE=1 python3 -B -m unittest tooling.test_package_source -v` | Pending final run | Packaging utility unit tests. |
| `bash -n` shell scripts | Pending final run | Shell parse only. |
| `bash tooling/check_kotlin_service_syntax.sh` | Pending final run | Kotlin M006 service against fake Android/Flutter API facades. |
| `bash tooling/check_kotlin_reminder_syntax.sh` | **PASS** | Kotlin scheduler/receivers compile against fake API facades; 9 policy assertions and 52 scheduler/receiver lifecycle assertions execute against in-memory fakes. |
| Android XML / JSON / YAML / relative import checks | **PASS** | XML 7/7, JSON 2/2, YAML 2/2, relative Dart imports 74/74 resolved; syntax/path only. |
| Dart tests | **156 declared, NOT RUN** | Nine new reminder policy/recovery tests added; no Dart SDK. |
| Flutter Pub / format / analyze | NOT RUN | Flutter/Dart missing. |
| Android Gradle build / APK | NOT RUN | Android SDK and Gradle missing. |
| ADB / realme device tests | NOT RUN | ADB and handset unavailable. |

The JVM scheduler harness is materially stronger than a syntax-only check but remains a fake-platform test. It does not verify Android AlarmManager timing, manifest packaging, runtime permissions, notification channels, boot behavior on OEM firmware, Doze restrictions or real process death.


## M008.1 reminder recovery hardening — checkpoint 028

| Check | Result | Scope |
|---|---:|---|
| `python3 -B tooling/verify_workspace.py` | **162/162 PASS** | Static source contracts, parser/path/manifest assertions; not Dart type analysis. |
| `PYTHONDONTWRITEBYTECODE=1 python3 -B -m unittest tooling.test_package_source -v` | **7/7 PASS** | Archive exclusion, reproducibility, file hashes, path, CRC and executable-mode tests. |
| `bash tooling/check_kotlin_reminder_syntax.sh` | **9 rule + 52 lifecycle assertions PASS** | Kotlin compiles/runs against test-only in-memory Android/JSON facades; not Android SDK or runtime. |
| `bash tooling/check_kotlin_service_syntax.sh` | **PASS** | Kotlin microphone service/stream compile against test-only API facades; not Android SDK/AGP. |
| Python AST, Android XML, JSON/YAML parsing, relative Dart imports | **PASS** | Python AST 3/3, XML 7/7, JSON 2/2, YAML 2/2, imports 74/74 resolved; syntax/path only. |
| `bash -n` launch/validation scripts | **PASS** | `android/gradlew` plus both Kotlin facade scripts parse. |
| `git diff --check` | **PASS** | No whitespace errors in the reviewed source diff. |
| Dart tests | **156 declared, NOT RUN** | No Flutter/Dart toolchain. |
| Pub dependency resolution, Dart format/analyze | NOT RUN | No Flutter/Dart toolchain. |
| Android Gradle/AAPT build, APK, ADB install, realme runtime | NOT RUN | No Android SDK/Gradle/ADB/handset. |

The fake Kotlin harness checks ledger capacity behavior, boot-recovery marker retry, persisted-state ordering, malformed-ledger refusal, terminal ID immutability and notification receiver flow. It cannot prove AlarmManager timing, SharedPreferences durability after power loss, OEM background restrictions, notification permission behavior or physical reboot semantics.


## M008.1 cumulative archive and fresh-extraction acceptance

| Check | Result | Scope |
|---|---:|---|
| Source ZIP | **PASS: 174 entries** | 173 project files plus internal SHA-256 manifest. |
| ZIP CRC / paths / symlinks | **PASS** | No corrupt entries, duplicate names, traversal paths or symlink entries. |
| Internal manifest | **173/173 PASS** | Exact archive coverage and SHA-256 verification for every file. |
| Detached sidecar | **PASS** | `.zip.sha256` digest matches the archive. |
| Executable modes | **PASS** | Gradle wrapper and Kotlin validation scripts retain executable bits. |
| Fresh extraction | **173/173 PASS** | Extracted bytes match all manifest digests. |
| Extracted workspace checker | **162/162 PASS** | Static source contracts only. |
| Extracted packager unit tests | **7/7 PASS** | Standard-library packaging tests. |
| Extracted Kotlin facade tests | **PASS** | Microphone service compiles; reminder harness: 9 policy + 52 lifecycle assertions against fake Android/JSON APIs. |
| Dart tests | **156 declared, NOT RUN** | Flutter/Dart unavailable. |
| Pub / format / analyzer / Android APK / ADB / realme | **NOT RUN** | Required SDKs and physical handset unavailable. |

Archive acceptance does not equal Flutter compilation or Android runtime acceptance. The fresh-extraction reminder lifecycle facade rerun timed out after the 9-rule smoke; the full 9-rule + 52-lifecycle harness had passed from the source workspace. This timeout is not a Dart/Android build result.


## M009/M010 archive extraction result

`NORYX_MOBILE_FLUTTER_MILESTONES_009_010_SOURCE.zip` contains 179 entries: 178 project files plus the internal SHA-256 manifest. ZIP CRC, unique/traversal-safe paths, full manifest coverage, all 178 per-file hashes, executable metadata and detached `.zip.sha256` sidecar passed. A fresh extraction passed the workspace checker 166/166, acceptance tests 17/17 and packager tests 7/7. Fresh extracted Kotlin microphone service facade compilation passed. The reminder rule smoke passed 9 assertions, but the later full reminder lifecycle smoke timed out during the fresh-extraction run; the full 9 + 52 test-facade harness passed from the original source workspace.


## M010.1 source verification — 2026-12-20

- `python3 -B -m unittest tooling.test_acceptance_tools -v`: **25/25 PASS**. Uses synthetic APKs and fake ADB/Build-Tools; not real ADB or Package Manager.
- `python3 -B tooling/verify_workspace.py`: **168/168 PASS**.
- `python3 -B -m unittest tooling.test_package_source -v`: **7/7 PASS**.
- Python source AST/compilation, Android XML, project JSON/YAML syntax, Dart relative import path checks and shell syntax: results recorded in checkpoint 031.
- Flutter/Pub/Dart formatting/analyzer/156 Dart tests, PowerShell scripts, Android Gradle/APK build, real APK signature/alignment, ADB and physical realme tests: **NOT RUN** because required host tools/device are unavailable.
