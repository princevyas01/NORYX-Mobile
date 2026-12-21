# Architecture and product decisions

1. **Fresh workspace, no destructive recovery.** The earlier ZIPs described in the handoff were not attached and were not found in Library search/listing. A new source foundation was created; no claim is made that it is a patch of the old scaffold.
2. **Offline-first routing.** Deterministic native commands precede model reasoning. Cloud inference is a separate explicit action and never an automatic fallback.
3. **Gemini key storage is not consent.** The API key is stored via secure storage. Every generation request needs a new task-scoped grant containing the exact payload, reason, approval timestamp and unique task ID.
4. **API-key validation is separately consented.** Tapping Validate opens a dialog describing that the API key will be sent in an HTTPS header to Google's Models API. It does not submit task content.
5. **No direct calls.** Call requests resolve contacts, require explicit in-app confirmation and pass the number to Android `ACTION_DIAL`. The app does not request `CALL_PHONE`.
6. **No `QUERY_ALL_PACKAGES`.** App launch uses a finite package allowlist and declared package queries. Arbitrary app discovery is not promised.
7. **Accessibility is optional and user-enabled.** The service reads visible accessibility text and skips nodes marked as password fields. It is exported for system binding and protected by `BIND_ACCESSIBILITY_SERVICE`.
8. **Voice remains unavailable until genuine runtime wiring exists.** KWS, owner speaker verification, ASR and TTS are not operational. The current service fails closed and never captures microphone audio.
9. **Model import does not mean runtime compatibility.** SHA-256 manifests detect file changes. Model architecture, tokenizer, configuration, license, RAM and runtime compatibility must be independently verified.
10. **Reminder timing is inexact.** The first milestone uses `AlarmManager.setAndAllowWhileIdle` without exact-alarm access. Doze/OEM policies can delay it; reboot restoration is not implemented.
11. **Physical model sizing is deferred.** The real device must be inspected for ABI, RAM, storage, API and thermal behavior before choosing local model sizes.
12. **No production claim for an unverified inference plugin.** The declared `llama_flutter_android` package publisher is unverified on pub.dev; review exact source and transitive native artifacts before production use.
13. **Do not store voiceprint data yet.** Secure Gemini key storage is implemented; voice enrollment, speaker profile encryption and biometric material storage are not. No placeholder voiceprint is created.

14. **Separate Gemini enablement from key storage.** A key can exist in secure storage while the integration remains disabled. Missing/false enablement state blocks both API validation and generation inside `GeminiService`, not only in the UI. Key removal disables first. This is a defense-in-depth app policy, not a network firewall against modified application code.
15. **Recheck cloud gate at dispatch.** Re-read the enabled flag after async key/model/journal work and immediately before the HTTP request. A request already dispatched cannot be recalled; disabling affects requests not yet dispatched.
16. **Inject Gemini credentials for deterministic policy tests.** `GeminiCredentialStore` isolates the service from the Android secure-storage plugin; tests use an in-memory fake and `MockClient`. Test code is present but awaits execution on a Flutter toolchain.
17. **Treat model import as a transaction.** Use a validated leaf name, collision-safe `.part` staging, SHA-256 calculation, final rename and manifest commit. Remove staged/copied files if import fails. The manifest explicitly marks assets `imported_not_runtime_verified`; file integrity is not model/runtime compatibility.

18. **Validate stored Gemini model IDs at use time.** Model IDs are validated when selected and again before URL construction during generation. Secure-storage corruption must not turn a stored preference into an arbitrary endpoint path.
19. **Consume consent grants before asynchronous work.** A grant task ID is marked used before the first `await`, preventing concurrent or retried invocations from racing through the check.


## Milestones 003-004 decisions

The detailed engineering decisions are maintained in `.agent/DECISIONS.md`. The key changes are Flutter >=3.50.1/Dart >=3.14.0, retention of the compatible Flutter 3.50 Android template pins, and separate non-destructive Windows preflight and physical realme ADB discovery scripts. No model sizes are selected before actual handset evidence.


20. **Bound Gemini consent resource and diagnostic exposure.** Consent IDs are validated to 128 ASCII characters, prompt content to 64 KiB UTF-8, and the human-readable rationale to 240 characters. Consumed IDs remain tracked until the two-minute grant lifetime plus allowed clock skew expires; the registry is capped at 512 live IDs and rejects new cloud calls at capacity rather than evicting still-valid replay protection. Runtime diagnostics must not persist user-provided task IDs, reasons or prompt text.


21. **Metadata-only cloud operations still require explicit one-use consent.** Gemini Models API key validation is a remote disclosure of the stored API key, even though it does not transmit task text. `validateKeyAndListModels` therefore requires a fresh, two-minute, single-use `GeminiValidationConsent`; the UI constructs it only after the validation dialog is approved. Validation IDs use a narrower bounded grammar and share the process-wide replay registry under a separate namespace.
22. **Bound remote response processing and credential headers.** Gemini API keys are trimmed before secure storage and rejected if too long or containing HTTP control characters. Model path segments are capped at 128 characters. Models-list responses are capped at 256 KiB and generation responses at 1 MiB, with streamed reading and a total body deadline; non-success response bodies are discarded within a smaller 32 KiB ceiling and are never copied into diagnostics.

## 23. M007.4: do not follow redirects with API-key-bearing Gemini requests

Both Gemini requests now use `http.AbortableRequest` with `followRedirects = false`. The endpoint is fixed to `generativelanguage.googleapis.com`; redirect responses are treated as failures rather than followed. This prevents implicit request replay and limits ambiguity around forwarding the `x-goog-api-key` header. The API uses the abortable facility already available in the pinned `package:http` 1.6.x dependency; no new package was introduced.

## 24. M007.4: one deadline and cancellation across the HTTP response lifecycle

The deadline now covers waiting for response headers and consuming/draining the body. Timeout, oversize, stream/body-processing failures complete the request abort trigger. The native default `IOClient` documents abort support; injected clients are not assumed to provide cancellation semantics. Response-size limits and discard-only error handling remain unchanged.
