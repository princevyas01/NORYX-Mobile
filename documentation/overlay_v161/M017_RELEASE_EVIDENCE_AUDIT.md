# M017 release evidence auditor

**Tool:** `tools/noryx_release_gate.py`  
**Version:** 0.2.0  
**Status:** Host-tested documentary gate; not an Android release verifier and not app release acceptance.

## Purpose

M017 requires a complete source archive, debug and release APKs, model manifest, license notices, release notes, and evidence for the actual Flutter/Android/device acceptance checks. This auditor validates a manifest against the bytes staged in one release directory. It fails closed on missing or duplicate roles, wrong package ID, digest mismatch, invalid paths, symlinks, ZIP traversal and file/directory conflicts, case-colliding paths, bounded manifest/evidence reads, corrupt ZIPs, malformed evidence, missing exact PASS markers, stale/future evidence, and a source ZIP with common signing-key/generated-build/credential indicators.

A fully green result is `READY_FOR_FINAL_HUMAN_REVIEW`. The tool never reports `COMPLETE` and always states its limitations. Hashes prove file consistency only; they do not prove who generated a log or whether a device was honestly tested. Human review against original command output and the handset remains mandatory.

## Required artifacts

| Role | Required content |
|---|---|
| `flutter_source_zip` | One top-level Flutter project root, `pubspec.yaml`, `pubspec.lock`, `lib/main.dart`, Android manifest, Gradle app configuration, exact active `applicationId = com.noryx.mobile` |
| `debug_apk` | Debug APK ZIP bytes with SHA-256 |
| `release_apk` | Release APK ZIP bytes with SHA-256; must differ from debug APK |
| `model_manifest` | Model inventory and provenance manifest, including explicit empty inventory when no weights ship |
| `license_notices` | Third-party attribution and license report |
| `release_notes` | Version, build identity, known limitations and installation/upgrade notes |

The source archive audit rejects `.git`, `.dart_tool`, `build`, `.gradle`, signing-key extensions, `key.properties`, non-example `.env` files and common Google/AWS/private-key patterns in recognized text files. This is a conservative lint, not a full secret scanner. Review the source manually too.

The 0.2.0 auditor also rejects traversal/absolute paths, symlinks, duplicate or case-colliding ZIP members, and files used as parent directories in source/APK ZIPs. The manifest must be a non-symlink file inside the release root. Reads are bounded: release manifest and model manifest 10 MiB each, license/release text 5 MiB each, evidence logs 16 MiB each. Artifact and evidence paths cannot alias one another under Windows case-insensitive comparison.

The model manifest must be UTF-8 JSON with `schema_version: 1` and a `models` array. An empty array explicitly means no model weights are included. Each included model record must provide a unique `model_id`, `version`, basename-only `file_name`, 64-character SHA-256, license identifier and source/provenance string. `size_bytes`, when present, must be a positive integer. Absolute local paths are rejected to avoid disclosing the owner's storage layout.

## Required evidence checks

Each evidence row must contain `check`, `status: PASS`, `exit_code: 0`, exact `application_id`, a UTC timestamp no more than seven days before `audit_created_at_utc`, the actual command, a relative text-log path, and SHA-256 of that log. The log must contain exactly the marker `NORYX_CHECK: <check> PASS`.

Required checks:

- `source_identity`
- `dependency_lock`
- `flutter_analyze`
- `flutter_tests`
- `debug_build`
- `release_build`
- `apk_package_id`
- `apk_sdk_abi`
- `apk_signature`
- `device_install`
- `foreground_launch`
- `offline_smoke`
- `permission_security_review`
- `m011_cross_language_voice_evaluation`
- `m012_offline_voice_lifecycle`
- `m013_local_model_runtime`
- `m014_local_data_migration`
- `m015_cloud_consent_and_gmail_oauth`
- `m016_action_confirmation_biometric`
- `m016_runtime_permission_paths`
- `m017_upgrade_preservation`
- `dependency_license_audit`

The nine feature-level checks were added in auditor 0.2.0. They prevent a release bundle from passing solely on generic analysis/build/device smoke evidence while one of the named product milestones has no acceptance result. Each log must contain the exact marker for its own check, and the evidence must come from the authentic app and actual handset where the check is device-dependent.

Use a release staging layout such as:

```text
release-staging/
  release-manifest.json
  artifacts/
    noryx-source.zip
    app-debug.apk
    app-release.apk
    models.json
    THIRD_PARTY_NOTICES.md
    RELEASE_NOTES.md
  evidence/
    source-identity.txt
    flutter-analyze.txt
    flutter-tests.txt
    debug-build.txt
    release-build.txt
    apk-inspection.txt
    device-install.txt
    foreground-launch.txt
    offline-smoke.txt
    permission-security-review.txt
```

## Manifest shape

The manifest uses relative POSIX paths regardless of host OS. Calculate each digest from final bytes after copying the artifact/log into the staging directory.

```json
{
  "schema_version": 1,
  "application_id": "com.noryx.mobile",
  "release_version": "1.0.0+1",
  "audit_created_at_utc": "2026-12-20T12:00:00Z",
  "artifacts": [
    {"role": "flutter_source_zip", "path": "artifacts/noryx-source.zip", "sha256": "<64 lowercase hex>"},
    {"role": "debug_apk", "path": "artifacts/app-debug.apk", "sha256": "<64 lowercase hex>"},
    {"role": "release_apk", "path": "artifacts/app-release.apk", "sha256": "<64 lowercase hex>"},
    {"role": "model_manifest", "path": "artifacts/models.json", "sha256": "<64 lowercase hex>"},
    {"role": "license_notices", "path": "artifacts/THIRD_PARTY_NOTICES.md", "sha256": "<64 lowercase hex>"},
    {"role": "release_notes", "path": "artifacts/RELEASE_NOTES.md", "sha256": "<64 lowercase hex>"}
  ],
  "evidence": [
    {
      "check": "flutter_analyze",
      "status": "PASS",
      "application_id": "com.noryx.mobile",
      "captured_at_utc": "2026-12-20T11:55:00Z",
      "command": "flutter analyze",
      "exit_code": 0,
      "path": "evidence/flutter-analyze.txt",
      "sha256": "<64 lowercase hex>"
    }
  ]
}
```

The sample shows one evidence record only. A real release manifest must include all 22 checks and all six artifact roles. Do not type PASS markers into logs to make a gate green; copy original command output, add the required check header with a wrapper that records the exit code, then hash the final log.

## Run

From the staging root:

```bash
python tools/noryx_release_gate.py audit \
  --root . \
  --manifest release-manifest.json \
  --out reports/m017-release-audit.json
```

Exit codes: `0` means every documentary requirement is internally consistent and the bundle is ready for final human review; `2` means blocked findings; `1` means the manifest/tool invocation could not be processed.

## Explicit verification limits

- ZIP CRC checks do not decode Android binary manifests, inspect APK signing blocks, or validate certificate lineage.
- APK package ID, minSdk, ABI and signature must be established by the real M010.2 Android tooling evidence, not by this script.
- Evidence producers/device identity are not cryptographically authenticated by this tool.
- ADB installation, resumed activity, offline inference, microphone behavior, battery/thermal data and sensitive-action security still need real device observations.
- This auditor has only synthetic fixture tests in the current workspace. No genuine NORYX release artifacts exist here.
