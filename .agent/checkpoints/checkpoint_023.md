# Checkpoint 023 — M007.1 bounded-tail migration boundary correction

**Date:** 2026-12-20
**Project:** NORYX Mobile (`com.noryx.mobile`)
**Current source stage:** M007 Action Security + M007.1 audit-journal reliability hardening
**Status:** Checkpoint 023 source ZIP independently accepted after clean extraction. Flutter/Dart, Android and handset checks remain NOT VERIFIED.

## Finding and correction

The legacy-log compaction helper previously skipped the first retained line whenever the byte-window offset was non-zero. If the offset happened to begin exactly after an LF byte, the first retained line was already a complete record, but the helper discarded it as though it were a partial record. The helper now inspects the preceding byte and skips the first retained fragment only when the window actually begins inside a record.

Added a focused Dart regression test that constructs equal-sized JSONL records, chooses a maximum byte window aligned exactly to a record boundary, triggers legacy migration and asserts that both complete retained records survive. The M007.1 journal test count is now ten and total declared tests are 131.

## Required verification

The final M007.1 source ZIP contains 153 entries: 152 project files plus the internal manifest. CRC, exact manifest, 152/152 SHA-256 entries, detached checksum, executable modes, clean extraction and byte-for-byte comparison passed. Fresh extracted checker 143/143; packager tests 7/7; Python AST 3/3; Android XML 7/7; JSON 2/2; YAML syntax; relative imports 74/74; shell syntax and Kotlin M006 facade compile passed. Flutter/Dart tests are NOT RUN because no SDK is available.

## Security boundaries retained

No new capabilities are enabled. Voice/LLM/background/external action principals remain denied; calls remain exact-confirmation `ACTION_DIAL` only; mandatory pre-dispatch journal failures still block dispatch. The journal remains neither encrypted nor tamper-proof. Production voice commands remain DISABLED.

## Exact next action

Next action: on Windows 11 run `tooling\verify_build_environment.ps1`, authorize the physical realme over USB, run `tooling\collect_device_report.ps1`, then `tooling\verify_and_build.ps1`. Execute all 131 Dart tests, resolve Pub/analyzer/Gradle failures, build and install the APK, and run M006/M007/M007.1 handset acceptance before beginning speaker-verification integration.
