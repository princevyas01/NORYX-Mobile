# M015 Gmail OAuth integration addendum

**Source overlay revision:** 1.5.0  
**Status:** Native/Dart bridge candidates implemented in the detached overlay. Not yet registered or compiled inside the authentic NORYX app.

## Scope design

The two permissions are intentionally separated:

| Feature | Requested scope | What it authorizes |
|---|---|---|
| Search/read mail | `https://www.googleapis.com/auth/gmail.readonly` | Read messages and settings |
| Create/manage drafts and native authorized send | `https://www.googleapis.com/auth/gmail.compose` | Draft management and API-level email sending |

Google classifies both scopes as restricted. `gmail.compose` is not a drafts-only scope. The NORYX interface explains that this scope permits sending. NORYX must enforce sending through M016's native one-use authorization, content preview, and explicit confirmation. No Flutter `sendEmail` method exists.

Do not request `https://mail.google.com/`, `gmail.modify`, or other wider scopes.

## Native flow

1. `NoryxGmailBridge` requires a visible Activity before connect, disconnect, search, read, or draft operations.
2. `GoogleIdentityGmailAuthProvider.authorizeForUi()` invokes Google Identity `AuthorizationClient.authorize()`.
3. A consent `PendingIntent` is presented through the attached Activity. The Activity result is parsed using `getAuthorizationResultFromIntent()`.
4. Required grants are checked before NORYX returns an authorized result.
5. Native REST operations obtain a short-lived access token off the main thread. The token is not serialized into a Flutter method-channel map and is not stored in NORYX preferences/database.
6. HTTP 401 triggers an attempt to clear the invalid Google token. A clear failure is retained as a suppressed diagnostic and never logs the token.
7. Disconnect calls Google `revokeAccess()`.
8. Sending is not exposed by this bridge. It must use the M016 native action router, a one-use action permit, exact draft-content review, and explicit confirmation.

The NORYX app must still validate the concurrency/security properties of its M016 router. Gmail REST does not provide an atomic compare-and-send operation for a draft; the code re-fetches and verifies the draft immediately before sending, but another Gmail client could theoretically mutate the draft between verification and the send request. Do not describe this as a cryptographic atomic guarantee. Prefer to create a new draft for each send authorization and keep the interval between verification and send minimal. Network loss or a 5xx after dispatch can also make the send outcome uncertain. The adapter raises a dedicated unknown-outcome error; the UI must instruct the user to check Gmail Sent before retrying. Never automatically retry a send request.

## Google Cloud setup required outside source code

1. Use the Google Cloud project owned by the app publisher.
2. Enable Gmail API.
3. Configure OAuth consent screen, product name, support/privacy details and allowed test users.
4. Register an Android OAuth client for the exact `com.noryx.mobile` package and SHA-1 signing certificate fingerprint(s). Register the debug and production signing certificates separately when needed.
5. Never put a Google OAuth client secret or server secret in the Android package.
6. Configure restricted-scope verification and any applicable additional assessment before public distribution. The `gmail.readonly` and `gmail.compose` scopes are restricted.
7. Add the Android dependency only after confirming the authentic app Gradle/AGP compatibility:
   `implementation("com.google.android.gms:play-services-auth:22.0.0")`
8. Retain the existing repositories and dependency locking/verification. Do not add legacy Google Sign-In APIs. The August 26, 2026 Google Play services release notes state that legacy Google Sign-In APIs were removed from `play-services-auth` 22.0.0; `AuthorizationClient` remains the relevant authorization API.

## Exact integration checklist

- [ ] Confirm original app namespace/application ID is `com.noryx.mobile`.
- [ ] Confirm package and debug/release signing SHA-1 fingerprints with Gradle and apksigner.
- [ ] Enable Gmail API and configure Android OAuth client in owner's Cloud project.
- [ ] Add `play-services-auth:22.0.0` only after checking compatibility.
- [ ] Register `NoryxGmailBridge` once in actual Flutter engine/plugin registration.
- [ ] Ensure `NoryxGmailAuthRegistry.provider` is not overwritten by a second provider.
- [ ] Add `NoryxGmailAccessScreen` to existing settings navigation without replacing the app design.
- [ ] Test read-only consent independently from compose consent.
- [ ] Verify that `gmail.compose` alone creates drafts and that no read grant is silently requested for draft-only operations.
- [ ] Verify visible Activity checks and configuration-change cancellation.
- [ ] Verify token not present in Dart maps, logs, reports, crash outputs, DB or preferences.
- [ ] Verify disconnect/revoke and re-consent.
- [ ] Test expired/revoked token HTTP 401 handling.
- [ ] Test Gmail paging, empty results, malformed data, large response, network loss and rate limiting.
- [ ] Verify no Flutter send method exists.
- [ ] Integrate sending only through the M016 one-use action path, with a preview that includes recipient, subject and body/hash, device authentication where the M016 policy requires it, and explicit final confirmation.
- [ ] Document the non-atomic Gmail draft verify/send race and uncertain network-outcome behavior in the security review.
- [ ] Run `flutter analyze`, Flutter tests, Android Gradle compile, emulator/device tests and fresh-install/upgrade tests.

## Evidence boundary

This overlay contains source code and static Python contract tests only. It has not been compiled against the authentic NORYX Gradle project, has not completed live Google OAuth, and has not accessed a Gmail account. Do not mark M015 integrated/complete until the actual app build, consent and API test evidence exists.
