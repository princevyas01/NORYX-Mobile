# Milestone 007.1 — Audit journal reliability hardening

## Scope

This is a security/reliability addendum to M007, not a new product capability. It hardens the local app-private JSONL journal used for diagnostics and mandatory pre-dispatch action authorization. It does not make the journal encrypted, tamper-proof, remotely backed up, or forensic-grade.

## Implementation

- All appends and recent-log reads are serialized through one FIFO future chain. A failed operation is returned to its caller but does not poison subsequent queue entries.
- Required audit writes propagate failures. The action router blocks dispatch if the mandatory pre-dispatch record cannot be persisted.
- Non-security diagnostic writes are best-effort and cannot make a completed unrelated operation fail.
- Event names are bounded to 80 characters. Encoded JSONL records are bounded to 8 KiB.
- The active file is rotated at 256 KiB, retaining at most one previous segment. Legacy oversized files are migrated using complete bounded tail records.
- Recent reads use bounded tail-byte reads and return at most 500 lines (150 by default).
- Interrupted final appends are isolated before the next valid append; malformed/incomplete records are skipped by readback.
- A test-only directory provider and configurable byte caps allow deterministic filesystem tests.

## Regression coverage declared

Nine Dart tests cover pre-initialization fail-closed behavior, concurrent append serialization, oversized record refusal and queue recovery, rotation, legacy-log migration, interrupted-tail recovery, bounded readback, best-effort diagnostics and invalid-event recovery. These are declarations only until `flutter test` runs on a working Flutter/Dart toolchain.

## Verification boundaries

Source-only checks and clean-extraction package acceptance passed. Dart format/analyzer/tests, Pub dependency resolution, Android Gradle compilation, APK generation, ADB installation, runtime audit validation and physical realme testing remain unverified.
