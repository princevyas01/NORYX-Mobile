# Checkpoint 004: milestone 002 privacy and import hardening, pre-change

- Project: NORYX Mobile (`com.noryx.mobile`).
- Date: 2026-12-19.
- Branch: `main`.
- Starting commit: `45170d2740b027d4dfc7e3fd53fdeae0105cd38d`.
- Stage: source foundation exists; no Flutter/Android toolchain or physical handset in this execution environment.
- Last successful check: `python tooling/verify_workspace.py` (12/12), `sh -n android/gradlew`, YAML/JSON parse, `git status` clean.
- Planned changes: explicit Gemini integration-enable gate enforced in the network service, user-visible opt-in switch, and transactional/reserved-name-safe model imports.
- Constraints: preserve LOCAL ONLY default, keep every task-specific Gemini confirmation, never start microphone capture, and do not claim Android build or device validation.
- Files expected to change: `lib/core/storage/secure_store.dart`, `lib/core/services/gemini_service.dart`, `lib/features/settings/settings_screen.dart`, `lib/features/chat/chat_screen.dart`, `lib/core/services/model_store.dart`, tests, and recovery documentation.
- Rollback: `git revert` the milestone 002 commit if required; no user data or model files are present in the repo.
