# M012 Android Microphone and Wake-Word Lifecycle Research

**Status:** Research/design plus a separately compilable Kotlin/JVM policy reference; neither is wired into the missing Flutter application.  
**Target package:** `com.noryx.mobile`  
**Evidence date:** 2026-12-20  
**Device-specific facts:** Unknown until the Realme handset is recovered through USB ADB.

## 1. Decision

NORYX must not attempt to run an always-on microphone service from process startup or a boot receiver. The user must deliberately arm listening from a visible NORYX activity while `RECORD_AUDIO` is granted. For Android 14+ targets, the microphone foreground-service type and its permission are mandatory, and microphone permission is subject to while-in-use restrictions. Android documentation says a microphone foreground service cannot normally be created while the app is already backgrounded. Android 14+ also restricts microphone foreground-service starts from `BOOT_COMPLETED`; Android 15 retains that prohibition.

After reboot, NORYX therefore starts in `STOPPED`, even if the last saved preference was `ARMED`. The saved preference may be used to display “previously armed” but must never automatically open the microphone. This is a product safety decision, not an OS workaround.

## 2. State machine

| State | Microphone | KWS | ASR | LLM | TTS | Exit condition |
|---|---:|---:|---:|---:|---:|---|
| `STOPPED` | Off | Off | Off | Off | Off | Explicit arm action from visible app UI |
| `ARMED` | Low-power local capture only | On | Off | Off | Off | Wake detected, stop, permission loss, service failure |
| `WOKEN` | Short command capture | On/transitioning | Not yet | Off | Off | Capture closed and command segment ready |
| `PROCESSING` | Off | Off | On demand | On demand | On demand | Response generated, cancellation, timeout, error |
| `SPEAKING` | Off | Off | Off | Unloaded/idle | On demand | Playback completion or user stop |
| `RECOVERABLE_ERROR` | Off | Off | Off | Off | Off | Explicit user retry or return to stopped |

All transitions are serialized. A stop request increments a lifecycle generation and invalidates in-flight model loads/audio callbacks. `STOPPED` is authoritative: no microphone capture object, no audio callback, no KWS engine handle, and no active microphone foreground service may remain.

## 3. Android service requirements

For target API 34+ when using a microphone foreground service:

- Manifest service declares `android:foregroundServiceType="microphone"`.
- Declare `android.permission.FOREGROUND_SERVICE`.
- Declare `android.permission.FOREGROUND_SERVICE_MICROPHONE`.
- Request `android.permission.RECORD_AUDIO` at runtime and confirm it is granted before starting.
- Start from a visible activity while the user is actively arming the feature; do not try to start it from a background worker or a boot receiver.
- Call `startForeground()` with the microphone service type and show a clear, persistent state notification.
- Provide a notification stop action and an in-app stop action. Both must be idempotent.
- Catch and record `SecurityException`, `ForegroundServiceStartNotAllowedException`, and startup timeout failures without leaving UI state falsely marked `ARMED`.

Android 13+ notification permission is separate. The system does not require `POST_NOTIFICATIONS` merely to start an FGS, but when denied, the FGS notification is omitted from the notification drawer while the FGS remains represented in Task Manager. Product policy should require notification permission before arming so the user has a durable visible control and state explanation. This is stricter than the OS minimum and must be explained in onboarding.

Do not use `BOOT_COMPLETED` to arm or start microphone capture. Do not use a generic background scheduler to bypass while-in-use rules. If the OS or OEM kills the service, transition to `STOPPED`/recoverable error and require a fresh user action; do not silently restart microphone capture.

## 4. Flutter/native boundary (proposed contract only)

The genuine `MainActivity.kt`, existing `AndroidBridge`, and `VoiceService` were not recovered. Therefore these names are proposed contract semantics, not a claim that existing MethodChannel names are known.

The bridge should expose typed operations equivalent to:

- `getMicrophoneCapabilityState()`
- `requestMicrophonePermission()`
- `armWakeListening()`
- `stopWakeListening()`
- `getWakeListeningState()`
- `getMicrophoneServiceDiagnostics()`

Responses must use a closed enum and structured error code. Dart cannot directly set native state to `ARMED`; it must wait for native confirmation after service startup and audio capture initialization. Any bridge timeout leaves the UI in `STOPPED` or `RECOVERABLE_ERROR`, never optimistic `ARMED`.

The native service owns `AudioRecord`, wake engine lifetime, notification lifetime and teardown. Flutter owns user-facing controls and state presentation. Do not keep a second microphone capture pipeline alive in Dart while the native service is armed.

## 5. Model and privacy sequencing

- `ARMED`: only the selected lightweight KWS runtime and audio capture buffers may be resident. Do not load full ASR, LLM, TTS, speaker embedding or screen-understanding models.
- Wake detected: capture a bounded command segment, stop the KWS capture session or transition through one mutually exclusive audio owner, then process.
- Speaker similarity, if eventually retained, is a low-trust personalization hint only. It must not authenticate the user, authorize a command, reject a command as a security measure, or gate tool execution.
- Sensitive operations use Android device/biometric authentication and explicit action confirmation.
- Never store raw wake audio by default. Diagnostic capture must be a separate explicit opt-in with automatic expiry and deletion.
- A microphone privacy toggle, permission revocation, audio-device loss, service death or stop action clears buffers and unloads the wake engine.

## 6. Required physical-device tests

No simulator can close these acceptance tests. On the actual Realme handset, collect build fingerprint, API level, target SDK, battery optimization configuration and OEM background restrictions.

1. Fresh install; microphone and notification permissions denied: NORYX stays `STOPPED`; no service and no audio capture.
2. Grant only microphone: app explains why notification permission is required by product policy and remains stopped.
3. Grant both, arm from visible activity: microphone foreground service appears; system privacy indicator behaves as expected.
4. Home-screen transition and screen-off: armed KWS remains operational under tested OEM policy; no ASR/LLM/TTS load before wake.
5. Explicit stop from UI and notification: capture closes, wake runtime unloads, notification ends, state is `STOPPED`.
6. Force-stop, process kill, memory pressure, service exception: no false `ARMED`; no automatic microphone restart.
7. Reboot: no mic service starts; state is `STOPPED` until the user re-arms in the visible app.
8. Revoke `RECORD_AUDIO`, deny notification permission later, or turn off global microphone access: fail closed and release audio resources.
9. Start/stop repeated rapidly; race requests; ensure there is never more than one active audio owner.
10. Incoming call, Bluetooth route changes, headset unplug, audio focus loss and thermal pressure: no stuck recorder or leaked native model handle.
11. Confirm notification channel, stop action, battery behavior and microphone privacy indicators on the exact Realme firmware.

## 7. Acceptance criteria

M012 cannot pass on source inspection alone. It requires:

- Correct manifest/service permission declarations for the actual target SDK.
- A single native audio owner and serialized state transitions.
- STOPPED means zero microphone capture and no wake model loaded.
- ARMED means KWS-only processing and a user-visible active indicator.
- No boot-started or silent microphone restart.
- No security dependency on speaker similarity.
- Tests 1-11 pass on the actual Realme phone, with logs and resource measurements.

## 8. Official references

- Foreground service declaration and permissions: https://developer.android.com/develop/background-work/services/fgs/declare
- Microphone foreground-service type and runtime prerequisites: https://developer.android.com/develop/background-work/services/fgs/service-types
- Background foreground-service start restrictions and while-in-use permission restrictions: https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start
- Android 14 foreground-service type requirements: https://developer.android.com/about/versions/14/changes/fgs-types-required
- Android 15 `BOOT_COMPLETED` restrictions: https://developer.android.com/about/versions/15/changes/foreground-service-types
- Android 13 notification runtime permission behavior: https://developer.android.com/develop/ui/compose/notifications/notification-permission
- Android AccessibilityService lifecycle and user enablement: https://developer.android.com/reference/android/accessibilityservice/AccessibilityService

## 9.1 Kotlin/JVM policy reference

`reference/m012/` contains a pure reducer for the lifecycle and resource-policy transitions, preflight checks, generation-tagged callback rejection, process-restart behavior, and fail-closed cleanup. It is compiled and tested on the JVM without Android dependencies. It deliberately returns effect commands rather than touching Android APIs. The native adapter must execute them serially and confirm actual service/audio readiness before publishing state. See `reference/m012/README.md`.

This reference code is not a foreground service, manifest patch, Flutter bridge, AudioRecord owner, wake-word implementation, ASR/TTS engine, or physical-device test. M012 application implementation remains incomplete.

## 9. Current blocker

The real Flutter tree, its current manifest/target SDK, native service code, Flutter channel names, and Realme device/API are unavailable in this execution workspace. No application source files were changed by this research note. Implementation must begin only after authentic project recovery and M010.2 acceptance.

## 10. Platform cross-check (2026-12-20)

The current official Android documentation confirms the start boundary: Android 12/API 31+ restricts foreground-service starts from the background; microphone FGS access is subject to while-in-use permission restrictions; for Android 14+ targets, the microphone service type and required permission are checked when the service is created. Keep startup bound to a visible user action and handle `ForegroundServiceStartNotAllowedException` / `SecurityException` as fail-closed outcomes. Sources: https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start and https://developer.android.com/develop/background-work/services/fgs/service-types.

Android 13+ does not require `POST_NOTIFICATIONS` solely to launch a foreground service, but the FGS still has to supply its notification; when denied, that notification is not shown in the notification drawer although the FGS remains represented in Task Manager. NORYX's stricter permission gate is therefore a product decision for a reliable visible stop path, not an Android launch requirement. Source: https://developer.android.com/develop/ui/compose/notifications/notification-permission.
