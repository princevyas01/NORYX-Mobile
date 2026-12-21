# Milestone 006: Local wake-word and microphone diagnostic

Status: source implemented; static structure verified; Dart/Android/device execution not verified.

## Scope and safety boundary

This milestone adds one deliberately narrow capability: a user-tapped, local-only wake-word diagnostic using sherpa-onnx Zipformer2 keyword spotting and an Android microphone foreground service.

It does **not** implement the production voice agent. A detected wake phrase stops microphone capture. It does not record a following command, perform speaker verification, run ASR, call an LLM, invoke Gemini, or execute an Android action. `VoiceAuthService.isOperational` remains `false`; `NoryxController.armVoice()` therefore continues to refuse production voice arming. This is intentional fail-closed behavior, not an unfinished authentication bypass.

## Runtime topology

1. The user opens Security Centre and taps **Start wake test**.
2. Flutter checks that an imported KWS pack is structurally valid and hash-verified.
3. A resource-admission policy checks Android API level, process ABI/bitness, kernel-visible system RAM, low-memory state, free RAM and thermal state.
4. A dedicated Dart isolate initializes sherpa FFI with `initBindingsAsync()` in that isolate. It owns the `KeywordSpotter`, `OnlineStream`, native decode loop and their explicit `free()` calls.
5. Flutter attaches the EventChannel listener before asking Android to start capture.
6. `MainActivity` accepts the request only while its Activity is resumed, the EventChannel has a listener, and microphone/notification grants are present. The notification grant is a deliberate NORYX visibility policy, not a general Android prerequisite for launching every foreground service.
7. `VoiceCaptureService` starts as a non-sticky microphone foreground service, displays an ongoing notification, and captures mono 16 kHz PCM16 frames with `AudioRecord`.
8. Bounded frames are converted from little-endian signed PCM16 to normalized float samples and passed to the KWS isolate.
9. A wake event causes the engine to stop capture and dispose the isolate worker. Runtime, sequence, queue or resource failures also stop capture.

The app does not register a boot receiver and does not automatically arm after reboot. Android's microphone permission is while-in-use restricted. A microphone foreground service must be started while the app has a visible Activity (unless a documented system exemption applies); NORYX takes the stricter visible-Activity path. Android 14+ also requires the `microphone` service type, `FOREGROUND_SERVICE_MICROPHONE`, and granted `RECORD_AUDIO` permission. On Android 13+, `POST_NOTIFICATIONS` is not required merely to start an FGS: when denied, the FGS still appears in Android's active-app/Task Manager surface while its notification is omitted from the normal notification drawer. NORYX intentionally refuses to arm without this grant so the owner has a persistent drawer-visible status and one-tap Stop action. This is an application safety policy stricter than the platform minimum, not an Android limitation. See the Android references below.

## Audio and back-pressure contract

- Sample rate: 16,000 Hz.
- Channels: mono.
- Encoding: signed PCM16 little-endian.
- Native frame target: 1,600 samples (100 ms); short positive reads are forwarded as received.
- Dart frame payload maximum: 8,192 bytes; payload must be non-empty and even-sized.
- Native main-thread-post queue: at most 8 pending PCM events.
- KWS worker: at most 4 unacknowledged frames.
- Frame sequence must be strictly contiguous. A duplicate, loss or reorder is an error and capture stops rather than feeding discontinuous audio into a streaming decoder.
- The audio event channel generation invalidates stale events when a listener detaches or reattaches.
- Raw PCM is transient in process memory. This source does not persist it to disk or the runtime journal.
- Native EventChannel queue-overflow errors carry the exact capture ID. Dart filters every stream event by that ID, so an overflow cannot be silently discarded as an uncorrelated/stale event.

These bounds reduce unbounded in-process buffering. They do not guarantee a fixed end-to-end Flutter engine queue size or a particular real-time factor on every Android device. Physical latency and overload behavior must be measured on the target handset. The Dart worker acknowledges each consumed frame; an invalid acknowledgement, sequence gap, decode error or queue saturation is treated as a fatal diagnostic error. The worker reads `getResult()` immediately after every `decode()` inside the `isReady()` loop, resets the stream on a non-empty keyword, acknowledges the current frame and breaks before accepting already-queued post-wake audio.

## Model pack contract

The importer accepts exactly these five files:

1. One `encoder-*.onnx` file.
2. One `decoder-*.onnx` file.
3. One `joiner-*.onnx` file.
4. `tokens.txt`.
5. `keywords.txt`.

Encoder, decoder and joiner must have the same Zipformer2 model variant in the filename. Supported naming is constrained to `epoch-N-avg-N-chunk-8-left-N` or `epoch-N-avg-N-chunk-16-left-N`; an optional `.int8` quantization suffix is allowed. The same chunk size/checkpoint is required, while the official model documentation permits INT8 encoder/joiner with an FP32 decoder.

Limits:

- Each ONNX file: 128 MiB maximum.
- Each text file: 2 MiB maximum.
- Manifest: 64 KiB maximum.
- Five model files combined: 192 MiB maximum.
- Keyword text: 16 KiB and 32 usable entries maximum.
- Token vocabulary: 250,000 entries maximum.

The manifest includes each file's byte count and SHA-256. The importer writes to a stage directory, checks copied byte counts and hashes, validates the staged pack and only then renames it into `models/kws/active`. A previous active pack is temporarily retained as `.active_previous_*` while the replacement commits. Import, inspection and recovery use the same serialized in-process lock. If the active directory is corrupt, recovery searches the newest valid previous directory. A torn regular-file or symlink entry at the active path is quarantined instead of being followed or overwritten.

The manifest's license field is informational, not proof of rights. The app does not bundle model weights. The owner must check the license/terms for the exact selected model release before importing, using or redistributing it.

### Creating the custom keyword file

Do not type `HEY NORYX` directly as a raw line in `keywords.txt`. sherpa-onnx keyword files contain model-tokenized pieces. The sherpa documentation provides `sherpa-onnx-cli text2token`; the exact `--tokens-type` (and `--bpe-model` or `--lexicon` where required) depends on the selected model's tokenizer. Some token types require the original label as `@...`; the original phrase must follow the tool's tokenizer-specific formatting rules.

Illustrative workflow, not a universal command (fill `--tokens-type` and optional model tokenizer arguments from the selected model card):

```text
sherpa-onnx-cli text2token --tokens <model>/tokens.txt --tokens-type <model-token-type> --text wake_phrases.txt keywords.txt
```

The source validator checks token membership and metadata order/ranges, but it cannot prove that the ONNX graph loads, tokenizer provenance matches, a phrase is detectable, or false-accept rate is acceptable. Test the generated keyword using the upstream command-line spotter with recorded positive and negative audio before importing it into NORYX. A manifest hash proves only that imported bytes have not changed since the local manifest was generated; it does not authenticate the upstream publisher or model card.

## Zipformer2 chunk variants

The official sherpa pretrained-model documentation lists Zipformer2 KWS model filenames using `epoch-...-avg-...-chunk-8-left-...` and `chunk-16` variants. Its current example reports a 160 ms model latency for chunk-8 and 320 ms for chunk-16, with a lower-latency/accuracy trade-off; those figures are model/documentation figures, not NORYX measurements. Do not mix chunk-8 and chunk-16 components in one pack. Its example also confirms that an INT8 encoder and joiner can be used with an FP32 decoder.

## Resource policy

Before constructing the worker and again after model initialization, NORYX obtains Android device telemetry. While armed, it rechecks every five seconds. Admission rejects:

- Android API below 26;
- ABI/process bitness mismatch or unsupported ABI;
- less than 2 GiB kernel-visible total RAM;
- Android low-memory state;
- missing or inconsistent RAM telemetry;
- available RAM below the computed reserve;
- severe, critical, emergency or shutdown thermal states;
- non-positive or over-limit model pack sizes.

The required available-memory threshold is the maximum of 768 MiB, 512 MiB plus twice the total pack bytes, 1.25 times Android's memory threshold, and 8% of kernel-visible total RAM. This is an intentionally conservative heuristic, not a formal upper bound on ONNX Runtime working memory and not an allocation guarantee. Thermal status can be unknown on older Android versions; unknown is tolerated because the platform may not expose a value, but it is not positive evidence that the handset is cool. The RAM/ABI gates remain active, and the exact realme handset still requires sustained load/thermal/battery tests.

## Dependency and licensing notes

- `sherpa_onnx` is pinned exactly to `2.0.4` in `pubspec.yaml`.
- Pub.dev identifies Android support for ARM64 and ARM32 and lists Apache-2.0 for the package. Pub.dev currently marks the package uploader as unverified; the exact resolved archive and packaged Android native libraries must be inspected on the build host after `flutter pub get`.
- Model weights are separate works and may carry different licenses/terms.
- Runtime execution is explicitly CPU-only in this milestone. No NPU/GPU offload is enabled or claimed.

## Stop acknowledgement and reader-thread ownership hardening

The native lifecycle is guarded by a **process-wide microphone lease**, not
only a field on one Android `Service` instance. The lease is acquired before
constructing/starting `AudioRecord` and atomically stores the owning Service,
immutable owner capture ID and exact worker `Thread`. A replacement Service
cannot open a competing recorder while that worker remains alive. The lease is
released only after the reader is observed dead. A failed startup before a
reader exists releases the lease and publishes the owner/pending stop IDs; a
failed `Thread.start()` also completes those acknowledgements instead of
stranding the reservation.

All `AudioRecord` configuration and hardware operations now run on the
`NORYX-AudioCapture` worker, including `getMinBufferSize()`, `Builder.build()`,
`startRecording()`, blocking `read()`, stop and release. The Android Service main
thread is limited to permission checks, foreground notification setup, lease
publication and worker start. Cancellation is checked after potentially slow
configuration/build/start stages, so a Stop arriving while initialization is
in progress prevents the reader from proceeding into normal capture. The
process lease includes the worker reference before `Thread.start()` so the
startup interval is represented as an active reservation rather than a gap.

Every native stream event is tagged with the session's `captureId`. Flutter
ignores events with an ID different from the currently expected session. A stop
request registers its ID against the process-wide reader before requesting
shutdown. If a new Flutter engine requested stop while an older reader was
still active, that requested ID is retained with the old reservation and
receives STOPPED only after the actual reader exits. Duplicate STOPPED IDs are
suppressed in a bounded, 64-entry process-local set. A bounded cancellation
ledger also prevents a late `ACTION_START` from opening the microphone after a
Stop was already acknowledged.

**Foreground-service visibility is retained through shutdown.** A correlated
Stop request does not call `stopService()` while a reader lease is active. The
existing owner Service sets a stop-after-reader-exit flag, updates its ongoing
notification to `NORYX is stopping`, and dispatches `AudioRecord.stop()` on a
dedicated daemon worker. The capture owner performs the single guarded
`release()` attempt. A daemon watcher joins the exact reader off the main thread
and only then clears the process lease, emits correlated STOPPED events, removes
the foreground notification and stops the Service. If a stop worker cannot be
created, NORYX emits `AUDIO_STOP_DISPATCH_FAILED`, retains the lease and
notification, withholds STOPPED and permits another explicit Stop to retry.
If an OEM driver remains blocked indefinitely, the notification remains visible
and re-arm stays refused instead of claiming that the microphone stopped.

EventChannel cancellation and Activity destruction now use the same reader-safe
stop path instead of calling `stopService()` directly. The service records the
latest capture ID before `startForegroundService()` is requested; if the
consumer detaches before Android delivers `ACTION_START`, that ID is marked
cancelled and the late start intent is rejected. When a reader is active,
consumer detachment requests Stop through the retained lease owner and keeps
the foreground notification visible until the reader exits. New starts arriving
while that Service is draining are rejected and attached to the pending stop
acknowledgement rather than starting a replacement reader.

Dart shutdown calls are coalesced onto one native stop operation. PCM forwarding
is disabled immediately, but the EventChannel listener remains attached until
a matching STOPPED acknowledgement arrives. The engine treats a delayed or
unconfirmed stop as an uncertain state, retains the active model-pack lease and
refuses re-arm. An ACK from an old capture cannot clear a newer capture's state.
The Android method result indicates that the stop request was registered, not
that the microphone is already released; only the correlated STOPPED event
settles that condition.

These guards reduce overlapping-reader and stale-acknowledgement races, but
remain source-level engineering. They do not prove that every OEM AudioRecord
driver will unblock after `stop()`, that the release attempt succeeds, nor
that the app process will remain alive to publish the delayed event. Android
documents `READ_BLOCKING` as waiting for the requested data; the exact
`stop()`/`release()` interaction with each OEM driver must be measured on the
handset. A service stop request removes its foreground notification, so the app
intentionally defers that request until reader exit. The exact realme handset
still requires blocked-read, stop-worker failure, retry, startup cancellation,
EventChannel detachment, Activity/engine recreation, process death, rapid
stop/re-arm, notification Stop, thermal and battery tests.

## Tests and verification status

Milestone 006 adds 41 Dart test declarations across five files:

- KWS model-store crash recovery: 7.
- Voice lifecycle/fail-closed behavior: 6.
- PCM conversion and frame contract: 5.
- KWS model pack validation: 18.
- KWS runtime admission: 5.

Together with 42 local-runtime tests and 12 existing regression tests, the source declares 95 Dart tests. They have **not** been executed because Flutter/Dart are unavailable in the authoring container. ONNX fixture bytes in tests are intentionally tiny placeholders: they validate manifests, bounds, filenames and recovery; they are not executable ONNX models.

Static checks can verify source structure and XML/JSON parsing only. No Dart type check, sherpa native load, Android compilation, APK build, ADB installation or physical microphone test has been established. No realme device report or KWS model weights are included. The source adds explicit handling for two timing edges found during review: if worker startup fails before publishing its command port, stop waits up to three seconds for the isolate's `finally` path to free native objects before force-killing it; and a wake detected in the narrow window before the UI's `arm()` Future completes is retained in the Security Centre instead of being overwritten by the expected startup-cancellation exception. Native `AudioRecord.read()` exceptions caused by an intentional stop/release are suppressed when `running` is already false, avoiding a false failure after STOPPED. These are source-level fixes, not device-verified behavior.

## Upstream references

- sherpa-onnx 2.0.4 package and platform support: https://pub.dev/packages/sherpa_onnx/versions/2.0.4
- sherpa Dart API keyword-spotter example: https://github.com/k2-fsa/sherpa-onnx/blob/master/dart-api-examples/keyword-spotter/bin/zipformer-transducer.dart
- sherpa Dart isolate initialization guidance: https://github.com/k2-fsa/sherpa-onnx/tree/master/dart-api-examples
- sherpa keyword file/tokenization guide: https://github.com/k2-fsa/sherpa/blob/master/docs/source/onnx/kws/index.rst
- sherpa pretrained KWS models and chunk variants: https://github.com/k2-fsa/sherpa/blob/master/docs/source/onnx/kws/pretrained_models/index.rst
- Android foreground-service type requirements: https://developer.android.com/about/versions/14/changes/fgs-types-required
- Android 13 notification permission and foreground-service notification behavior: https://developer.android.com/develop/ui/views/notifications/notification-permission
- Android restrictions on starting microphone foreground services from background: https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start
- Android AudioRecord blocking read contract: https://developer.android.com/reference/android/media/AudioRecord
- Android foreground-service stop and notification removal semantics: https://developer.android.com/develop/background-work/services/fgs/stop-fgs
- Android Service lifecycle and stopSelf/stopService behavior: https://developer.android.com/develop/background-work/services

## Checkpoint 015 — final native lifecycle source review

The additional source pass found and repaired two concurrency edges in the process-wide stop protocol:

- Pending capture IDs were stored under `processReaderLock` but the detached reservation's waiter set was iterated without that lock. Reader-exit publication now snapshots the waiter IDs while holding the same lock before emitting terminal events.
- If the daemon exit watcher could not be created and a new `ACTION_START` arrived after the old reader had died, a service already marked as draining could attach the new request to an already-dead reservation. The service now sweeps the process-wide lease before adding the new waiter. If the reader has exited, the old lease/ACK is completed; if it is still live, the new request remains attached and no second reader starts.

Consumer detachment is also correlated through pending and active capture IDs. When no reader reservation exists, the pending ID is settled before `stopService()` can cancel an undelivered start. When a reader exists, the owning foreground service is asked to stop and remains visible until the exact reader exits. A cancelled late `ACTION_START` cannot reopen the microphone.

These repairs are verified by static source assertions, not native concurrency tests. The target Android build, service instrumentation, actual sherpa model load and realme hardware tests remain unrun.


## Checkpoint 016 — Kotlin facade compile and unexpected worker termination

The native source review added a lightweight compiler check for environments without Android Studio/SDK: `tooling/check_kotlin_service_syntax.sh` compiles the actual microphone Service and EventChannel bridge against minimal test-only Android/Flutter API facades. Kotlin 1.9.0 completed this compile successfully. The facades are not production dependencies and cannot validate real platform signatures or the Android Gradle build.

The capture worker's `finally` path now also detects the case where an `Error` or other non-`Exception` throwable bypasses the normal catch branch while capture is still marked active. It flips the worker into fail-closed shutdown and keeps the ongoing notification in its stopping state until cleanup and exact reader-thread exit. This is source-level behavior and still needs device fault-injection testing.

## Checkpoint 017: exceptional teardown hardening

The capture owner finalizer now places the guarded release attempt in a `finally` path around recorder-state inspection/stop. A deeper `finally` schedules the reader-exit watcher even if the release attempt or stopping-notification update throws. This improves cleanup progress under non-`Exception` failures; it does not convert an attempted release into proof of OEM driver health. Current full workspace source contracts: 125/125. Kotlin facade compile: PASS, with the same non-SDK limitations recorded in `TEST_RESULTS.md`.
