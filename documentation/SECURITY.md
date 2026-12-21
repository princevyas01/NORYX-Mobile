# Security and consent boundaries

- No direct phone-call permission is declared. Call requests are resolved against local contacts, disambiguated when necessary, confirmed in the app, and passed to Android's dialer via `ACTION_DIAL`.
- Gemini is a separate, explicitly invoked function. Each request must carry a short-lived, single-use `CloudConsentGrant` generated only after a dialog displaying the exact text to send. The service rejects expired or reused task IDs.
- The API key is encrypted at rest by `flutter_secure_storage` on Android. It is never written to the runtime journal. It is loaded into memory for an approved request; do not log HTTP headers or raw request objects.
- Accessibility is optional, explicitly enabled in system settings, and can expose text in other apps. The service skips nodes marked as password fields, but no accessibility service can guarantee that every sensitive UI element is correctly marked.
- Voice activation and owner voice authentication are not implemented as working features in this milestone. The runtime fails closed and microphone capture stays off.
- High-risk actions (payments, sending messages/emails, deleting data, direct calling) must not be added without an explicit confirmation and appropriate Android biometric/device-authentication flow.

- The local action audit journal serializes writes, bounds each event and active log size, and retains one rotated prior segment. It remains app-private but is not encrypted or tamper-proof; local application code or a compromised device owner can modify/delete it.
