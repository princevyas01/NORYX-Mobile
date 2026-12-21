# NORYX Mobile — last known good source recovery

- Latest source checkpoint: `.agent/checkpoints/checkpoint_031.md`
- Local Git implementation commit: `b85db5a4987ae600fd40892e83fc412b02158589` on `master` (new history; prior archive omitted Git objects). Use `git rev-parse HEAD` for current metadata commit.
- Latest source milestone: M010.1 APK/device pre-install compatibility and timeout hardening.
- Source baseline archive: `NORYX_MOBILE_FLUTTER_MILESTONES_009_010_SOURCE.zip`.
- Latest source verification: acceptance tests 25/25; source packager tests 7/7; workspace checker 168/168.
- Runtime build/phone status: NOT VERIFIED. Flutter/Dart/Android SDK/Gradle/ADB/PowerShell and realme phone were not available in the authoring environment.
- Production voice commands: DISABLED.
- Exact next task: Windows Flutter/Pub/Gradle build acceptance, then read-only realme discovery and explicit physical-device install/launch/regression testing.

The imported source ZIP does not include historical `.git` objects. Treat the current files and checkpoint 031 as source of truth. Do not claim earlier commit IDs as present in this extracted workspace.
