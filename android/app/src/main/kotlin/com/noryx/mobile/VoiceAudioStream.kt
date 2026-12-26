package com.noryx.mobile

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import io.flutter.plugin.common.EventChannel
import java.util.ArrayDeque
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/** Bridges bounded PCM frames to the currently attached Flutter engine. */
object VoiceAudioStream {
    private const val TAG = "NORYX-VOICE"
    private const val MAX_PENDING_AUDIO_EVENTS = 8
    private const val OVERFLOW_WINDOW_MS = 5_000L
    private const val OVERFLOW_PERSIST_THRESHOLD = 5
    private val mainHandler = Handler(Looper.getMainLooper())
    private val pendingAudioEvents = AtomicInteger(0)
    private val overflowReported = AtomicBoolean(false)
    private val streamGeneration = AtomicLong(0)
    private val overflowCount = AtomicLong(0)
    private val droppedNoSink = AtomicLong(0)
    private val overflowWindowLock = Any()
    private val overflowTimestamps = ArrayDeque<Long>()
    @Volatile private var sink: EventChannel.EventSink? = null

    fun getOverflowCount(): Long = overflowCount.get()
    fun getDroppedNoSink(): Long = droppedNoSink.get()

    fun attach(eventSink: EventChannel.EventSink?) {
        // Invalidate already-posted events when an EventChannel is detached or
        // replaced. Otherwise a fast stop/re-arm can deliver old PCM sequence
        // numbers to a fresh KWS stream.
        streamGeneration.incrementAndGet()
        sink = eventSink
        synchronized(overflowWindowLock) {
            overflowTimestamps.clear()
        }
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
                val totalOverflows = overflowCount.incrementAndGet()
                val now = SystemClock.elapsedRealtime()
                val windowCount = synchronized(overflowWindowLock) {
                    overflowTimestamps.addLast(now)
                    while (overflowTimestamps.isNotEmpty() &&
                        (now - overflowTimestamps.first()) > OVERFLOW_WINDOW_MS
                    ) {
                        overflowTimestamps.removeFirst()
                    }
                    overflowTimestamps.size
                }
                if (windowCount >= OVERFLOW_PERSIST_THRESHOLD) {
                    reportQueueOverflow(generation, event["captureId"] as? String, windowCount)
                } else if (totalOverflows == 1L || totalOverflows % 5L == 0L) {
                    Log.i(
                        TAG,
                        "transient overflow dropped frame total=$totalOverflows win5s=$windowCount/$OVERFLOW_PERSIST_THRESHOLD"
                    )
                }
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

    private fun reportQueueOverflow(generation: Long, captureId: String?, windowCount: Int) {
        if (!overflowReported.compareAndSet(false, true)) return
        val posted = mainHandler.post {
            try {
                if (streamGeneration.get() == generation) {
                    val event = mutableMapOf<String, Any>(
                        "type" to "error",
                        "code" to "AUDIO_EVENT_QUEUE_OVERFLOW",
                        "message" to "Flutter could not keep up with microphone frames ($windowCount drops in 5s).",
                    )
                    // Dart filters every native event by its active capture ID.
                    captureId?.let { event["captureId"] = it }
                    Log.i(
                        TAG,
                        "persistent overflow emitted win5s=$windowCount overflowCount=${overflowCount.get()} droppedNoSink=${droppedNoSink.get()} pending=${pendingAudioEvents.get()}"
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
