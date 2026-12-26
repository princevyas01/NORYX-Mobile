package com.noryx.mobile

import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.EventChannel
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/** Bridges bounded PCM frames to the currently attached Flutter engine. */
object VoiceAudioStream {
    private const val TAG = "NORYX-VOICE"
    private const val MAX_PENDING_AUDIO_EVENTS = 8
    private val mainHandler = Handler(Looper.getMainLooper())
    private val pendingAudioEvents = AtomicInteger(0)
    private val overflowReported = AtomicBoolean(false)
    private val streamGeneration = AtomicLong(0)
    private val overflowCount = AtomicLong(0)
    private val droppedNoSink = AtomicLong(0)
    @Volatile private var sink: EventChannel.EventSink? = null

    fun getOverflowCount(): Long = overflowCount.get()
    fun getDroppedNoSink(): Long = droppedNoSink.get()

    fun attach(eventSink: EventChannel.EventSink?) {
        // Invalidate already-posted events when an EventChannel is detached or
        // replaced. Otherwise a fast stop/re-arm can deliver old PCM sequence
        // numbers to a fresh KWS stream.
        streamGeneration.incrementAndGet()
        sink = eventSink
        if (eventSink == null) overflowReported.set(false)
    }

    fun hasListener(): Boolean = sink != null

    fun emit(event: Map<String, Any>) {
        val generation = streamGeneration.get()
        val isAudio = event["type"] == "audio"
        if (sink == null) {
            if (isAudio) droppedNoSink.incrementAndGet()
            return
        }
        if (isAudio) {
            val pending = pendingAudioEvents.incrementAndGet()
            if (pending > MAX_PENDING_AUDIO_EVENTS) {
                pendingAudioEvents.decrementAndGet()
                overflowCount.incrementAndGet()
                reportQueueOverflow(generation, event["captureId"] as? String)
                return
            }
        }

        val posted = mainHandler.post {
            try {
                if (streamGeneration.get() == generation) {
                    sink?.success(event)
                }
            } finally {
                if (isAudio) pendingAudioEvents.decrementAndGet()
            }
        }
        if (!posted && isAudio) pendingAudioEvents.decrementAndGet()
    }

    private fun reportQueueOverflow(generation: Long, captureId: String?) {
        if (!overflowReported.compareAndSet(false, true)) return
        val posted = mainHandler.post {
            try {
                if (streamGeneration.get() == generation) {
                    val event = mutableMapOf<String, Any>(
                        "type" to "error",
                        "code" to "AUDIO_EVENT_QUEUE_OVERFLOW",
                        "message" to "Flutter did not consume microphone frames fast enough. Capture must stop.",
                    )
                    // Dart filters every native event by its active capture ID.
                    // Without this tag, an overflow would be discarded as a
                    // stale event and the diagnostic could keep running after
                    // the native queue had begun dropping audio frames.
                    captureId?.let { event["captureId"] = it }
                    Log.i(
                        TAG,
                        "overflow event emitted overflowCount=${overflowCount.get()} droppedNoSink=${droppedNoSink.get()} pending=${pendingAudioEvents.get()}"
                    )
                    sink?.success(event)
                }
            } finally {
                overflowReported.set(false)
            }
        }
        if (!posted) overflowReported.set(false)
    }
}
