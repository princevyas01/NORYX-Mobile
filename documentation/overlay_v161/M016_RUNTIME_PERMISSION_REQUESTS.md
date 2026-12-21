# M016 Runtime Permission Request Source

## Scope

This is a detached Android/Flutter source addition for the M016 action router. It implements a narrow, user-initiated runtime permission request path for two action features:

| Feature token | Android permission | Why it is needed |
|---|---|---|
| `contacts` | `android.permission.READ_CONTACTS` | Resolve a user-requested contact lookup |
| `torch` | `android.permission.CAMERA` | Use `CameraManager.setTorchMode` for the flashlight |

Flutter cannot submit arbitrary Android permission strings. The native bridge maps only those two fixed feature tokens. The request method runs only when a visible NORYX Activity is attached and the caller explicitly invokes `requestPermissionFor`.

## Result state machine

The channel returns one of:

- `granted`: permission is already granted or the Android result granted it.
- `needs_rationale`: Android recommends an explanation before retrying. The Flutter UI must explain the feature-specific use and let the user decide. Retry with `rationaleAcknowledged=true` only after the user chooses Continue.
- `denied_can_retry`: the user denied this request and the bridge permits one more user-initiated system request. Keep the feature unavailable until the user explicitly tries again.
- `settings_required`: the two system-request attempts have been used. Explain that the feature remains unavailable and offer the app details page.
- `manifest_missing`: the authentic app manifest does not declare the permission. This is an integration defect; do not request or mutate the authentic manifest blindly.

`openPermissionSettings` opens the app's system details page. It does not grant a permission or trigger a feature.

## Privacy and least privilege

- The code never requests `CALL_PHONE`, `SEND_SMS`, broad storage access, accessibility, location, or microphone permission through this M016 bridge.
- Calls use the system dialer; SMS and ordinary email use Android composers. NORYX does not directly send those messages through this path.
- Document access remains Storage Access Framework based.
- Contact data is queried only after `READ_CONTACTS` is granted and a user initiates contact lookup.
- Flashlight control requires CAMERA because Android's torch API is part of the camera subsystem. The screen must describe that narrow purpose before asking.
- Permission requests are not made at startup or on every screen render.
- The Android system remains the authority for grant/deny decisions.

## Integration requirements

1. Inspect the authentic `AndroidManifest.xml` and existing permissions before merging. Add only the permission declarations actually used by enabled features and confirm they match the privacy disclosure.
2. Merge the native source into the authentic app's package/source set and register `NoryxActionBridge` using the project's existing plugin/engine lifecycle. Do not register it twice.
3. Add a user-facing contacts flow: explain why contacts are needed, call `requestPermissionFor('contacts')`, handle each status, and only then call `searchContacts`.
4. Add a user-facing flashlight flow: explain that Android camera permission is used solely to control the torch, call `requestPermissionFor('torch')`, handle each status, and only then prepare/confirm the torch action.
5. When the result is `needs_rationale`, present a clear explanation before retrying with `rationaleAcknowledged=true`. Never set that flag automatically.
6. For `settings_required`, explain the consequence and call `openPermissionSettings` only after the user taps the settings action.
7. Verify permission revocation while NORYX is open, Activity recreation, permission denial, repeated denial, settings return, and process death on the actual Realme.
8. Ensure the authentic Activity host is a `FragmentActivity` before the biometric M016 path is used. Permission handling does not relax the biometric host requirement.

## Known limitations

- This remains detached source. No authentic Android manifest, Flutter screens, plugin registration, dependency lockfile, or SDK toolchain was available for compilation.
- The Android `ActivityPluginBinding` permission-result listener API must be compiled against the Flutter embedding version resolved by the genuine application.
- The `settings_required` classification is a conservative heuristic based on prior request tracking and `shouldShowRequestPermissionRationale`; OEM permission UX can vary. Always re-check `checkSelfPermission` after returning from settings.
- Android may revoke permissions or change policy independently. Every protected operation must continue to check the actual permission at execution time. `AndroidActionRouter` already checks before contact queries and torch activation.
