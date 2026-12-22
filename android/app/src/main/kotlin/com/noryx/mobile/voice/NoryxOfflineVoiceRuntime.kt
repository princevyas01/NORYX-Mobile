package com.noryx.mobile.voice

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.SystemClock
import java.io.Closeable
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

/**
 * Bounded offline voice orchestration:
 * wake-word -> one maximum 8-second follow-up utterance -> offline ASR ->
 * local responder -> offline TTS -> wake-word mode.
 *
 * EngineFactory is the only point that loads models. Its implementation must
 * use LocalModelStore + ModelAdmissionPolicy and must never download models.
 */
class NoryxOfflineVoiceRuntime(
    private val engineFactory: EngineFactory,
    private val localResponder: LocalResponder,
) : NoryxVoiceForegroundService.VoiceRuntime {

    interface EngineFactory {
        fun create(): SpeechEngineBundle
    }

    interface LocalResponder {
        /** Must remain on-device. Return null to decline unsupported commands. */
        fun respond(transcript: String): String?
    }

    interface SpeechEngineBundle : Closeable {
        fun wakeWordDetected(pcm16Mono: ShortArray, sampleRate: Int): Boolean
        fun transcribe(pcm16Mono: ShortArray, sampleRate: Int): String
        fun synthesize(text: String): SynthesizedSpeech
    }

    private val lock = Any()
    private val worker = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "NoryxVoiceTurn").apply { isDaemon = true }
    }
    private val timer = Executors.newSingleThreadScheduledExecutor { runnable ->
        Thread(runnable, "NoryxVoiceSessionTimer").apply { isDaemon = true }
    }
    private val running = AtomicBoolean(false)
    @Volatile private var statusCallback: ((String) -> Unit)? = null
    @Volatile private var engines: SpeechEngineBundle? = null
    @Volatile private var capture: AudioRecordCapture? = null
    @Volatile private var playback: Pcm16AudioPlayback? = null
    private var followupChunks = mutableListOf<ShortArray>()
    private var followupSamples = 0
    private var followupDeadline = 0L
    private var timeout: ScheduledFuture<*>? = null
    private var processing = false
    private var speaking = false

    override fun start(onStatus: (String) -> Unit) {
        check(running.compareAndSet(false, true)) { "Voice runtime already started" }
        statusCallback = onStatus
        try {
            val bundle = engineFactory.create()
            engines = bundle
            playback = Pcm16AudioPlayback()
            val input = AudioRecordCapture(
                onPcm = ::onPcm,
                onFailure = { failure ->
                    publish("audio_error:${failure.javaClass.simpleName}")
                    close()
                },
            )
            capture = input
            input.start()
            publish("armed")
        } catch (failure: Throwable) {
            running.set(false)
            cleanup()
            throw failure
        }
    }

    private fun onPcm(samples: ShortArray) {
        if (!running.get()) return
        var completedAudio: ShortArray? = null
        synchronized(lock) {
            if (!running.get() || processing || speaking) return
            val now = SystemClock.elapsedRealtime()
            if (followupDeadline != 0L) {
                followupChunks += samples
                followupSamples += samples.size
                if (followupSamples >= MAX_FOLLOWUP_SAMPLES || now >= followupDeadline) {
                    completedAudio = flattenAndClearLocked()
                    processing = true
                    timeout?.cancel(false)
                    timeout = null
                }
            } else {
                val detected = engines?.wakeWordDetected(samples, SAMPLE_RATE) == true
                if (detected) {
                    followupDeadline = now + FOLLOWUP_WINDOW_MS
                    followupChunks.clear()
                    followupSamples = 0
                    publish("wake_detected_followup_8s")
                    timeout?.cancel(false)
                    timeout = timer.schedule(::finishFollowup, FOLLOWUP_WINDOW_MS, TimeUnit.MILLISECONDS)
                }
            }
        }
        completedAudio?.let(::processTurn)
    }

    private fun finishFollowup() {
        val audio = synchronized(lock) {
            if (!running.get() || followupDeadline == 0L || processing) return
            val result = flattenAndClearLocked()
            processing = true
            timeout = null
            result
        }
        processTurn(audio)
    }

    private fun flattenAndClearLocked(): ShortArray {
        val bounded = minOf(followupSamples, MAX_FOLLOWUP_SAMPLES)
        val result = ShortArray(bounded)
        var offset = 0
        for (chunk in followupChunks) {
            if (offset >= bounded) break
            val count = minOf(chunk.size, bounded - offset)
            System.arraycopy(chunk, 0, result, offset, count)
            offset += count
            chunk.fill(0)
        }
        followupChunks.clear()
        followupSamples = 0
        followupDeadline = 0L
        return if (offset == result.size) result else result.copyOf(offset)
    }

    private fun processTurn(audio: ShortArray) {
        worker.execute {
            try {
                if (audio.size < SAMPLE_RATE / 2) {
                    publish("followup_too_short")
                    return@execute
                }
                publish("transcribing_offline")
                val transcript = engines?.transcribe(audio, SAMPLE_RATE).orEmpty().trim()
                if (transcript.isEmpty()) {
                    publish("no_speech_detected")
                    return@execute
                }
                publish("processing_locally")
                val response = localResponder.respond(transcript)?.trim().orEmpty()
                if (response.isEmpty()) {
                    publish("unsupported_local_task")
                    return@execute
                }
                publish("speaking_offline")
                val output = engines?.synthesize(response) ?: return@execute
                synchronized(lock) { speaking = true }
                playback?.play(output)
            } catch (failure: Throwable) {
                publish("voice_turn_failed:${failure.javaClass.simpleName}")
            } finally {
                audio.fill(0)
                synchronized(lock) {
                    processing = false
                    speaking = false
                }
                if (running.get()) publish("armed")
            }
        }
    }

    override fun close() {
        if (!running.getAndSet(false)) return
        publish("stopping")
        synchronized(lock) {
            timeout?.cancel(true)
            timeout = null
            followupChunks.forEach { it.fill(0) }
            followupChunks.clear()
            followupSamples = 0
            followupDeadline = 0L
        }
        capture?.close()
        capture = null
        timer.shutdownNow()
        worker.shutdown()
        val terminated = runCatching {
            worker.awaitTermination(SHUTDOWN_WAIT_SECONDS, TimeUnit.SECONDS)
        }.getOrDefault(false)
        if (terminated) {
            releaseEngines()
        } else {
            // A native inference call may ignore interruption. Never close its
            // engine concurrently; defer native teardown until its worker exits.
            worker.shutdownNow()
            Thread({
                while (!worker.isTerminated) {
                    runCatching { worker.awaitTermination(NATIVE_TEARDOWN_WAIT_SECONDS, TimeUnit.SECONDS) }
                }
                releaseEngines()
            }, "NoryxDeferredEngineTeardown").apply { isDaemon = true }.start()
        }
        publish("stopped")
        statusCallback = null
    }

    private fun releaseEngines() {
        runCatching { playback?.close() }
        playback = null
        runCatching { engines?.close() }
        engines = null
    }

    private fun cleanup() {
        runCatching { capture?.close() }
        capture = null
        runCatching { playback?.close() }
        playback = null
        runCatching { engines?.close() }
        engines = null
        worker.shutdownNow()
        timer.shutdownNow()
    }

    private fun publish(value: String) {
        statusCallback?.invoke(value)
    }

    companion object {
        const val SAMPLE_RATE = 16_000
        const val FOLLOWUP_WINDOW_MS = 8_000L
        private const val MAX_FOLLOWUP_SAMPLES = SAMPLE_RATE * 8
        private const val SHUTDOWN_WAIT_SECONDS = 5L
        private const val NATIVE_TEARDOWN_WAIT_SECONDS = 60L
    }
}

/** Synthesized PCM audio frame returned by an offline TTS engine. */
class SynthesizedSpeech(val samples: FloatArray, val sampleRate: Int)

/** Simple streaming PCM16 speaker. Waits for full drain before releasing audio. */
class Pcm16AudioPlayback : Closeable {
    private val stateLock = Any()
    @Volatile private var active: AudioTrack? = null
    @Volatile private var cancelled = false

    fun play(speech: SynthesizedSpeech) {
        require(speech.sampleRate in 8_000..48_000)
        require(speech.samples.isNotEmpty() && speech.samples.size <= speech.sampleRate * 60)
        // Cancel any previous playback immediately before starting a new clip.
        close()
        cancelled = false
        val pcm = ShortArray(speech.samples.size) {
            (speech.samples[it].coerceIn(-1f, 1f) * 32767f).toInt().toShort()
        }
        val minimum = AudioTrack.getMinBufferSize(
            speech.sampleRate,
            AudioFormat.CHANNEL_OUT_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        check(minimum > 0) { "AudioTrack does not support this output format" }
        val minChunkFrames = maxOf(minimum / 2, speech.sampleRate / 5) // ~200 ms ring buffer
        val bufferBytes = minChunkFrames * 2
        val track = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setSampleRate(speech.sampleRate)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .build()
            )
            .setBufferSizeInBytes(bufferBytes)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        check(track.state == AudioTrack.STATE_INITIALIZED) { "AudioTrack failed to initialize" }
        synchronized(stateLock) {
            active = track
        }
        try {
            track.play()
            val chunkSize = 2048 // ~85 ms at 24 kHz for responsive cancellation
            var offset = 0
            while (offset < pcm.size && !cancelled) {
                val count = minOf(chunkSize, pcm.size - offset)
                val written = track.write(pcm, offset, count, AudioTrack.WRITE_BLOCKING)
                check(written > 0) { "AudioTrack write failed: $written" }
                offset += written
            }
            if (!cancelled) {
                // With a ~200 ms streaming buffer, write() paces naturally at
                // real-time speed; drain the small remaining ring buffer before
                // calling release() so the final word is never clipped.
                val bufferDrainMs = ((minChunkFrames * 1000L) / speech.sampleRate.toLong()).coerceIn(150L, 450L) + 120L
                val deadlineMs = System.currentTimeMillis() + bufferDrainMs
                while (!cancelled && System.currentTimeMillis() < deadlineMs) {
                    try {
                        Thread.sleep(25L)
                    } catch (_: InterruptedException) {
                        break
                    }
                }
                if (!cancelled) {
                    runCatching { track.stop() }
                }
            }
        } finally {
            pcm.fill(0)
            speech.samples.fill(0f)
            synchronized(stateLock) {
                if (active === track) active = null
            }
            runCatching { track.release() }
        }
    }

    override fun close() {
        cancelled = true
        val track = synchronized(stateLock) {
            val current = active
            active = null
            current
        }
        if (track != null) {
            runCatching { track.pause() }
            runCatching { track.flush() }
            runCatching { track.release() }
        }
    }
}
