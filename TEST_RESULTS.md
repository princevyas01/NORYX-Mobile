# NORYX Mobile test results — M007.1 audit-journal hardening

**Current source milestone:** 007 with M007.1 journal, M007.2 consent, M007.3 bounded HTTP and M007.4 cancellable HTTP/redirect hardening.
**Status:** Source implementation and current authoring checks pass; Dart/Android build and physical realme acceptance NOT VERIFIED.

## Current executed M007 checks

| Check | Result | Evidence boundary |
|---|---:|---|
| `python3 -B tooling/verify_workspace.py` | **143/143 PASS** | Source-contract and repository structure assertions; not a Dart compiler. |
| Source packager unit tests | **7/7 PASS** | Exclusion, integrity, reproducibility and executable-mode regressions. |
| Python AST | **3/3 PASS** | All Python tooling parses. |
| Android XML | **7/7 PASS** | Well-formed only; not AAPT. |
| Project JSON | **2/2 PASS** | Root and agent state JSON. |
| `pubspec.yaml` | **PASS** | YAML parse only; no Pub dependency resolution. |
| Relative Dart imports | **74/74 resolved** | File paths exist; not Dart analysis/type checking. |
| Shell syntax | **PASS** | `sh -n` for Gradle bootstrap and Kotlin helper. |
| Kotlin service/stream facade compile | **PASS** | Kotlin 1.9.0 + test-only API facades; not Android SDK/AGP. |
| `git diff --check` | **PASS** | No whitespace issues in current working diff. |

## Dart test inventory

M006 and earlier source has 95 declared tests. M007 adds 26 declarations: 13 policy tests and 13 router/audit integration tests. M007.1 adds ten journal regression declarations. **147 declared tests total in the current source; NOT RUN** because Flutter and Dart are unavailable.

## M007 implementation summary

- Closed seven-capability UI allowlist; voice, LLM, background and external callers remain denied. New capabilities default to denied.
- Calls require normalized exact-target selection and a two-minute one-use confirmation; only Android `ACTION_DIAL` is used.
- Audit authorization is required before dispatch. Failed audit persistence blocks the operation; failed confirmation-issuance logging revokes the in-memory challenge. Audit events omit raw command, contact, phone, note, search and screen data.
- Native Android independently bounds contact lookup to 160 characters and accepts only normalized 6–15 digit dialer requests.
- Security Centre requests KWS microphone stop when covered, popped or backgrounded.

## M007 source archive acceptance

`NORYX_MOBILE_FLUTTER_MILESTONE_007_ACTION_SECURITY.zip` contains **148 entries** (147 project files + `SOURCE_ARCHIVE_MANIFEST.sha256`). Independent validation passed ZIP CRC, unique path, exact manifest coverage, all 147 file SHA-256 digests, exclusion checks, POSIX executable modes, detached SHA-256 sidecar, clean extraction, extracted workspace checker 138/138 and packager tests 7/7.

## Historical M006 evidence

The M006 checkpoint-019 source archive was 142 ZIP entries (141 source files + internal manifest) and previously passed 125/125 source checks, 7/7 packager tests, Kotlin facade compile, hash/CRC/exclusion/mode verification. These are historical M006 results, not M007 archive acceptance.

## Not run / not available

- All 145 declared Dart tests, including M007.1, M007.2 and M007.3 regressions.

- `flutter pub get`, lockfile generation, `dart format`, `flutter analyze`, `flutter test`.
- Android SDK/AGP build, APK build, ADB install/launch/logcat.
- Physical realme device discovery, contact/dialer testing, KWS/microphone runtime tests, battery/thermal benchmarks.
- Dart test suite and app runtime audit behavior.

No APK, release-signed binary, actual model weights, physical-device report or benchmark is claimed.


## M007.1 audit-journal changes

The runtime audit journal now serializes concurrent appends/readbacks, enforces an 8 KiB maximum encoded record and 80-character event name, rotates a 256 KiB active file to one previous segment, safely compacts oversized legacy files, isolates incomplete crash tails, keeps non-security diagnostic writes best-effort, and limits `readRecent` to 500 lines (150 default). Nine regression tests are present but NOT RUN. This remains app-private logging, not encrypted or tamper-proof audit storage.

Latest checks: **143/143** source assertions, **7/7** source-packager tests, Python AST 3/3, Kotlin microphone-service facade compile, shell syntax and `git diff --check` passed. Flutter/Dart tests, format, analyze, Pub, Android build, APK, ADB and phone validation remain NOT RUN.


## M007.1 final archive acceptance (2026-12-20)

| Check | Result | Boundary |
|---|---:|---|
| SHA-256 of candidate input ZIP and detached sidecar | PASS | Input sidecar matched before final re-package. |
| ZIP CRC / unique paths / exact internal manifest | PASS | 150 entries in the reviewed input archive; 149 file digests covered by the internal manifest. |
| Per-file SHA-256 | PASS | All 149 manifest digests matched archived bytes. |
| Executable archive metadata | PASS | `android/gradlew` and `tooling/check_kotlin_service_syntax.sh` are `0755`. |
| Independent fresh extraction | PASS | 150 files; byte-for-byte comparison against every ZIP entry succeeded. |
| Workspace checker on fresh extraction | 143/143 PASS | Structural/source-contract checks only. |
| Package-source unit tests on fresh extraction | 7/7 PASS | Python standard-library packager tests. |
| Python AST | 3/3 PASS | Tooling scripts parse. |
| Android XML | 7/7 PASS | Well-formedness only; no resource linking. |
| Project JSON | 2/2 PASS | Both tracked JSON state files parse. |
| Pubspec YAML | PASS | Syntax parsing only; no Pub solver. |
| Relative Dart imports | 74/74 PASS | File-path resolution only; not Dart type analysis. |
| Shell syntax | PASS | Gradle wrapper and Kotlin smoke script parse. |
| Kotlin M006 facade compile | PASS | Test-only Android/Flutter facades; not Android SDK/AGP compilation. |
| Dart test inventory | 145 declared, NOT RUN | Flutter/Dart unavailable. |
| Flutter format/analyze/Pub | NOT RUN | Toolchain unavailable. |
| Android APK / ADB / realme device | NOT RUN | SDK, ADB and physical handset unavailable. |

No APK or physical-device acceptance is claimed.


### Checkpoint 023 regression addition

- Added a boundary-aligned legacy log retention test and a source-contract assertion.
- M007.1 journal test declarations: 10; overall Dart declarations: 131; all NOT RUN.
- The checkpoint 023 archive must be packaged and independently extracted after this correction.


## Checkpoint 023 final package acceptance

- ZIP: 153 entries, 152 project files plus internal manifest; CRC PASS; unique paths PASS; exact manifest coverage PASS; 152/152 SHA-256 entries PASS.
- Detached SHA-256 sidecar: PASS.
- Exclusions and executable metadata: PASS.
- Fresh extraction: 153 files, byte-for-byte comparison PASS.
- Extracted workspace checker: 143/143 PASS; source packager tests: 7/7 PASS.
- Supplemental checks: Python AST 3/3, Android XML 7/7, JSON 2/2, Pubspec YAML syntax, relative Dart imports 74/74, shell syntax, Kotlin M006 test-facade compile PASS.
- Dart tests: 145 declared, NOT RUN. Flutter/Dart, Pub, Android SDK/AGP, APK, ADB and physical realme device validation remain NOT RUN.


## M007.2 cloud-consent hardening (source checks only)

- Bounded consent task IDs to 128 validated ASCII characters.
- Bounded consented UTF-8 prompt text to 64 KiB and the explanatory consent reason to 240 characters before network dispatch.
- Replaced the unbounded replay `Set` with an expiry-aware ordered registry capped at 512 live grants. A saturated registry fails closed rather than dropping replay protection for a still-valid token.
- Removed user-controlled task IDs, consent reasons and prompt text from Gemini runtime journal events; approval diagnostics retain only the chosen model ID and prompt byte count.
- Added three Dart regression declarations: oversized fields never reach HTTP, journal diagnostics omit task/reason/prompt, and expired replay IDs are pruned.
- Current declared Dart suite: **137 tests, NOT RUN**. Flutter/Dart are unavailable.
- Initial M007.2 source checker: **144/144 PASS**; package-source suite: **7/7 PASS**. These are not substitutes for `dart format`, `flutter analyze`, `flutter test`, Pub resolution or Android build/device acceptance.


## Checkpoint 024 current inventory and source review

- Current declared Dart tests: **137, NOT RUN** (95 earlier/M006 + 26 M007 + 10 M007.1 + 6 M007.2).
- Added M007.2 tests for exact configured-limit acceptance, fail-closed replay-registry saturation and replay rejection across separate GeminiService instances.
- Corrected five invalid Python-style string repetition expressions in Dart test fixtures; the source checker now rejects that source pattern.
- Current source-checker count and final source archive acceptance are in the checkpoint 024 delivery record.
- This does not substitute for `dart format`, `flutter analyze`, or `flutter test`; Flutter/Dart are still unavailable in the authoring container.


## M007.2 cross-instance replay correction

The replay registry is now app-wide for default service construction. This is required because Chat and Settings each instantiate `GeminiService`; an instance-local replay set would not protect against replay via a second instance. A sixth M007.2 test checks cross-instance replay. The current suite is **137 declared Dart tests, NOT RUN**.


## M007.3 — Gemini metadata consent and bounded HTTP responses

- The Models API validation method now requires a fresh `GeminiValidationConsent` and consumes it through the shared replay registry before asynchronous storage/network work. Validation IDs are bounded and the approval expires after two minutes (with at most five seconds of future clock skew).
- API keys are trimmed before saving, limited to 512 characters and rejected if they contain HTTP control characters. Model IDs are limited to 128 characters.
- HTTP response processing now uses `Client.send` and `StreamIterator`; the Models response is capped at 256 KiB, generation response at 1 MiB, and error bodies at 32 KiB. A total response-body deadline is applied and streams are cancelled on overflow or timeout.
- Added eight Dart regression declarations: metadata validation replay across service instances, expired/malformed validation consent, API-key normalization/control-character rejection, model-ID length bound, oversized Models API response, oversized generation response and error-body diagnostic privacy.
- Current declared suite: **145 tests, NOT RUN**. Flutter/Dart remain unavailable.
- Static workspace assertions: **150/150 PASS**; packager tests **7/7 PASS**. Python/XML/JSON/YAML/import/shell/Kotlin facade checks are source-only. No Dart test, Pub resolution, Flutter analysis, Android build or realme test is claimed.


## M007.3 source archive acceptance

Cumulative package `NORYX_MOBILE_FLUTTER_MILESTONE_0073_CLOUD_HTTP_BOUNDARY.zip` was independently checked and extracted into a fresh directory. The final archive contains 157 entries (156 project files + the internal SHA-256 manifest), 156/156 manifest digests match, ZIP CRC passes, paths are unique and traversal-safe, POSIX executable bits are preserved on `android/gradlew` and `tooling/check_kotlin_service_syntax.sh`, and the detached `.zip.sha256` sidecar matches the archive. The extracted copy passes the workspace source-contract checker **150/150**, packager tests **7/7**, shell syntax, Kotlin test-facade compile, Python AST 3/3, Android XML 7/7, JSON/YAML syntax, and 74/74 relative Dart imports.

This is source-package acceptance only. All 145 Dart tests remain NOT RUN; no Pub resolution, `dart format`, `flutter analyze`, Android APK, ADB installation or physical realme test has been performed.

## M007.4 inventory update

- Declared Dart test inventory: **147, NOT RUN** (two new M007.4 HTTP-boundary cases).
- New cases assert Models API and generation requests disable redirects and are abortable, and that a streamed response-limit failure triggers the abort signal.
- No Dart runtime, analyzer, Pub resolution or Android device/build verification is claimed.


## M007.4 source and package acceptance

- M007.4 source adds abortable `package:http` requests for both Gemini endpoints, disables redirects and applies one request-plus-response deadline. Two regression declarations verify request flags and abort signaling on response overflow.
- Current declared Dart suite: **147, NOT RUN**. Flutter/Dart are unavailable in this authoring environment.
- Static workspace source-contract checker: **153/153 PASS** (rerun from a clean workspace after removing generated `__pycache__`).
- Source packager standard-library unit tests: **7/7 PASS**.
- Python AST: **3/3 PASS**; Android XML: **7/7 PASS**; project JSON: **2/2 PASS**; Pubspec/other YAML syntax: **2/2 PASS**; Dart relative imports: **74/74 resolved**; shell syntax: PASS; Kotlin source facade compile: PASS against test-only Android/Flutter facades.
- These are source/package checks, not Dart type checking or Android SDK compilation. Pub resolution, `dart format`, `flutter analyze`, `flutter test`, APK build, ADB installation and physical realme validation remain NOT RUN.


## M007.4 cumulative ZIP acceptance

The archive has **159 entries** (158 source files + internal manifest), CRC and safe-path validation pass, symlinks are absent, 158/158 file digests match, launcher executable-mode metadata is preserved, and the detached SHA-256 sidecar matches. Independent clean extraction passes workspace assertions 153/153 and packager tests 7/7. Python AST 3/3, Android XML 7/7, JSON 2/2, YAML 2/2, relative Dart imports 74/74, shell syntax and Kotlin test-facade compile pass. The 147 Dart test declarations remain NOT RUN.


## M008.1 source-only checks

- Kotlin reminder rules smoke: 9 assertions PASS.
- Kotlin reminder scheduler/receiver lifecycle smoke: 52 assertions PASS using in-memory test-only Android/JSON facades. Added checks for failed terminal-store capacity preserving alarms, retriable boot recovery, terminal ID non-reactivation and malformed persisted ledger preservation.
- Kotlin scheduler, reminder receiver and boot receiver compile against those facades.
- Nine additional Dart tests are declared, bringing the overall inventory to 156. All 156 Dart tests remain NOT RUN until Flutter/Dart are available.
- Android Gradle build, APK, ADB installation, reboot test, Doze test and physical realme validation are NOT RUN.


## M008.1 cumulative source archive acceptance

Created `NORYX_MOBILE_FLUTTER_MILESTONE_0081_REMINDER_RECOVERY.zip` as a source-only package. The candidate archive contains 174 ZIP entries: 173 project files plus `SOURCE_ARCHIVE_MANIFEST.sha256`. CRC, unique/traversal-safe paths, symlink absence, exact manifest coverage and 173/173 SHA-256 entries pass. The detached `.zip.sha256` sidecar matches the package. POSIX executable bits are preserved for `android/gradlew` and the Kotlin verification scripts. A fresh extraction into `/mnt/data/noryx_m0081_acceptance` passed byte-for-byte comparison for all 173 manifest-listed source files. The extracted copy passed the workspace checker 162/162, package tests 7/7, shell syntax, Kotlin microphone-service facade compile and Kotlin reminder facade harness (9 policy + 52 lifecycle assertions).

This is source archive acceptance only. The 156 Dart tests remain NOT RUN; Flutter Pub resolution, Dart format/analyze, Android SDK/AGP APK build, ADB installation and physical realme testing remain NOT RUN. No APK or runtime/device acceptance is claimed.


## M009/M010 source acceptance — checkpoint 030

- `python3 -B tooling/verify_workspace.py`: **166/166 PASS**.
- `python3 -B -m unittest tooling.test_acceptance_tools -v`: **17/17 PASS**. Uses synthetic APKs and a fake command runner; does not communicate with Android or invoke real Build-Tools.
- `python3 -B -m unittest tooling.test_package_source -v`: **7/7 PASS**.
- Python syntax compilation: PASS.
- `bash -n android/gradlew tooling/check_kotlin_service_syntax.sh tooling/check_kotlin_reminder_syntax.sh`: PASS.
- M008.1 reminder facade suite: 9 policy + 52 lifecycle assertions PASS against test-only fake Android/JSON APIs.
- Full Dart suite: **156 declared, NOT RUN**.
- PowerShell scripts, Flutter/Pub, Dart format/analyze/tests, Android Gradle build, real APK verifier, ADB and physical realme tests: **NOT RUN**. Required tools/device absent.

- M009/M010 source ZIP: **179 entries** (178 project files + manifest); CRC/safe paths/178 hashes/sidecar/executable metadata PASS; fresh extraction checker **166/166**, acceptance tests **17/17**, packager tests **7/7**.
- Fresh-extraction Kotlin reminder harness: rule smoke 9 PASS, full lifecycle stage timed out; complete 9+52 reminder harness passed from source workspace.


## M010.1 source checks — 2026-12-20

- Acceptance tooling: 25/25 PASS (synthetic APK / mocked ADB and Build-Tools).
- Workspace static checks: 168/168 PASS.
- Source packager tests: 7/7 PASS.
- Python AST/source syntax, Android XML, JSON/YAML syntax, 74 Dart relative import paths and shell syntax: PASS where run; see checkpoint 031.
- 156 Dart tests, Flutter/Pub, PowerShell, Gradle/APK and physical device tests: NOT RUN.
