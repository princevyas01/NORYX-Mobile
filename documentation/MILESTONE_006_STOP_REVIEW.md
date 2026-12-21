# M006 native microphone stop and recovery review

**Project:** NORYX Mobile (`com.noryx.mobile`)
**Scope:** `VoiceCaptureService.kt`, `VoiceAudioStream.kt`, `MainActivity.kt`, Dart `SherpaSpeechEngine` and `AndroidBridge` coordination.
**Status:** Source review and Kotlin facade compilation passed. Android SDK build, instrumentation and physical realme validation remain NOT RUN.

## 1. Required invariants

1. No `AudioRecord` hardware call runs on Android's Service main thread.
2. One process-wide reservation identifies the exact owning Service, immutable owner capture ID and reader Thread before a worker can open the recorder.
3. A live or uncertain reader blocks a replacement recorder. There is no timeout-based success acknowledgement.
4. Native STOPPED is correlated to the caller's capture ID and emitted only after the exact reader Thread is no longer alive and its single guarded release attempt has been reached.
5. An attached consumer receives an ongoing microphone foreground-service notification. A stopping reader keeps that notification visible until reader-exit coordination removes it.
6. Dart stops forwarding PCM immediately when Stop begins, keeps the EventChannel attached while native stop is uncertain, and refuses re-arm until a matching terminal acknowledgement is observed.
7. Activity destruction and EventChannel cancellation use the same cancellation-aware stop path as an explicit stop.

## 2. Thread ownership

- **Android Service main thread:** permission/state checks, foreground notification work, process-lease coordination, launching workers and posting terminal Service teardown.
- **`NORYX-AudioCapture`:** minimum-buffer query, AudioRecord construction, recording start, blocking PCM read, guarded release and the fallback stop attempt when the stop daemon could not be dispatched or has settled.
- **`NORYX-AudioStop`:** off-main `AudioRecord.stop()` attempt. A latch reports completion to the capture owner; completion does not prove the OEM driver unblocked `read()`.
- **`NORYX-AudioStopAck`:** daemon that joins the exact capture Thread. Only after the reader is dead does it attempt to release the process-wide reservation and publish correlated STOPPED events.
- **Flutter/Dart:** owns KWS worker/isolate and model-pack lease; it is not allowed to infer native reader exit from a timeout.

All AudioRecord hardware calls remain off the Service main thread. They do not all run on one thread: stop attempts use the separate daemon, while capture-owner cleanup performs the final guarded release.

## 3. Stop sequence

1. `running` is cleared and the foreground notification changes to a visible stopping state.
2. When a recorder exists and the capture worker is alive, a stop daemon is started. Its `finally` always counts down the completion latch.
3. The capture owner waits for that attempt. If the read loop returns, the owner can perform a final stop attempt if the recorder still reports recording.
4. The guarded release attempt runs in a `finally` path even if recorder-state inspection or stop fails with a non-`Exception` throwable.
5. A deeper finalizer schedules the reader-exit watcher even if release or notification update propagates an error.
6. The watcher joins the exact capture Thread. No fixed timeout is treated as evidence of completion.
7. The process reservation is detached under its lock; pending correlated waiter IDs are copied while still holding that lock.
8. The owner and waiter STOPPED events are emitted once. The owner Service is posted to the main thread for foreground notification removal only after no live reader lease remains.

## 4. Failure matrix

| Failure or race | Current behavior | What is not guaranteed |
|---|---|---|
| User Stop during setup | `running=false`; capture owner checks cancellation after slow query/build/start stages and cleans up | Device/OEM startup call latency |
| Stop daemon creation/start fails | Clears failed latch state, emits `AUDIO_STOP_DISPATCH_FAILED`; capture owner can clean up after read returns; later explicit Stop may retry | A permanently blocked OEM `read()` may remain blocked |
| `AudioRecord.stop()` throws an Exception | Stop worker counts down; capture owner tries final stop and guarded release | That stop actually interrupts the driver read |
| Recorder-state inspection or stop throws an Error | Nested finalizers still reach guarded release and reader watcher dispatch | Successful hardware release; error may still terminate the worker after cleanup |
| `AudioRecord.release()` throws | Release is marked attempted before call; nested finalizer still schedules reader watcher | Hardware/driver cleanup beyond the release attempt |
| Notification update fails with an Exception | Existing foreground notification is retained; error is ignored | Vendor notification rendering behavior |
| Notification update throws an Error | Deeper `finally` still schedules reader watcher | Process survival or Android FGS policy behavior |
| Reader is permanently stuck in OEM read | Reservation retained; STOPPED withheld; re-arm blocked; stopping state remains | Eventual recovery without OS/process intervention |
| Reader-exit watcher cannot be created | Reservation remains; later explicit stop/start sweep may clear only after exact Thread is dead | Prompt cleanup without another trigger |
| EventChannel/Activity detaches before START delivery | Pending capture ID gets cancellation tombstone and is settled before service cancellation; late START is rejected | Android intent delivery timing beyond the app's process lifetime |
| Concurrent waiter registration vs lease removal | Pending IDs copied under the same lease lock when detached; late registrar sees no lease and settles its own ID | Correctness under actual OEM scheduler/device stress until instrumented |

A STOPPED event means the reader Thread exited and the code reached its guarded release attempt. It is not a vendor-level guarantee that every hardware resource is healthy or physically released.

## 5. Correlation and concurrency repairs

- Capture IDs are registered before `startForegroundService` is requested.
- A cancellation tombstone rejects an ACTION_START delivered after its caller has already cancelled.
- The process lease is acquired before starting the capture Thread; a second Service cannot open a competing microphone.
- A new start to a draining Service sweeps an exited prior reservation before it registers a waiter.
- `publishReaderExit` snapshots waiter IDs under the same lock used to detach the process lease.
- EventChannel generation invalidates already-posted PCM events after detach/reattach.
- Native PCM events are bounded; overflow reports a tagged terminal error rather than silently feeding discontinuous audio.
- Dart validates the capture ID and monotonically increasing frame sequence, disables PCM forwarding on stop, coalesces stop operations and blocks re-arm while shutdown is uncertain.

## 6. Source-level checks

- Static workspace contract checker: **125/125 PASS**.
- Kotlin 1.9.0 compiled `VoiceCaptureService.kt` and `VoiceAudioStream.kt` against test-only Android/Flutter API facades: **PASS**.
- Source packager unit suite: **6/6 PASS**.
- Python AST: **3/3 PASS**; Android XML: **7/7 PASS**; JSON state: **2/2 PASS**; YAML syntax: PASS; relative Dart imports: **71/71 resolve**; shell syntax and `git diff --check`: PASS.

The facade compile does not verify Android SDK/AndroidX/Flutter method signatures, manifest merging, Gradle plugin integration, resource linking, native library packaging or device execution. The Dart tests are declared but not executed because Flutter/Dart is unavailable in the authoring environment.

## 7. Required device acceptance

On the realme handset, instrument at least:

- Start then immediate Stop during minimum-buffer query, construction and `startRecording`.
- Normal 16-kHz capture and frame sequence integrity.
- Stop while blocking `read()` is active.
- Repeated stop when the first daemon stop returns but OEM read does not unblock.
- Stop daemon thread creation failure injection where practical.
- `AudioRecord.stop()` and `release()` exception injection through a test seam or instrumented fake.
- Activity destruction, EventChannel cancel/reattach and pending START cancellation.
- Rapid stop/re-arm and Service recreation.
- Process death, OEM background kill, notification Stop and foreground-service notification behavior.
- Battery, thermal, RAM, false-positive/negative wake trials and long-run microphone capture.

Do not enable production commands based on this KWS diagnostic. Owner speaker verification, replay resistance, post-wake command capture, VAD, ASR, TTS and typed action authorization remain separate unfinished milestones.
