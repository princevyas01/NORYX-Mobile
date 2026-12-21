package com.noryx.mobile.voice

import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import java.io.Closeable
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

/**
 * Single-owner 16 kHz mono PCM16 capture loop. The owner is the voice
 * foreground service/runtime; do not create a second AudioRecord elsewhere.
 */
class AudioRecordCapture(
    private val onPcm: (ShortArray) -> Unit,
    private val onFailure: (Throwable) -> Unit,
    private val sampleRate: Int = 16_000,
    private val chunkMillis: Int = 100,
) : Closeable {
    private val running = AtomicBoolean(false)
    @Volatile private var recorder: AudioRecord? = null
    @Volatile private var worker: Thread? = null

    @Synchronized
    fun start() {
        check(!running.get()) { "Audio capture is already running" }
        require(sampleRate in 8_000..48_000)
        require(chunkMillis in 20..500)

        val minimum = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        check(minimum > 0) { "AudioRecord reported an unsupported input configuration" }
        val chunkSamples = sampleRate * chunkMillis / 1_000
        val bufferBytes = maxOf(minimum, chunkSamples * 2 * 2)

        val record = AudioRecord(
            MediaRecorder.AudioSource.VOICE_RECOGNITION,
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            bufferBytes,
        )
        check(record.state == AudioRecord.STATE_INITIALIZED) {
            record.release()
            "AudioRecord initialization failed"
        }

        recorder = record
        running.set(true)
        try {
            record.startRecording()
            check(record.recordingState == AudioRecord.RECORDSTATE_RECORDING) {
                "AudioRecord did not enter recording state"
            }
        } catch (failure: Throwable) {
            running.set(false)
            recorder = null
            record.release()
            throw failure
        }

        worker = thread(name = "NoryxAudioCapture", isDaemon = true) {
            val buffer = ShortArray(chunkSamples)
            try {
                while (running.get()) {
                    val count = record.read(buffer, 0, buffer.size, AudioRecord.READ_BLOCKING)
                    when {
                        count > 0 -> onPcm(buffer.copyOf(count))
                        count == 0 -> Unit
                        count == AudioRecord.ERROR_DEAD_OBJECT -> error("AudioRecord was reclaimed by Android")
                        count < 0 -> error("AudioRecord.read failed with code $count")
                    }
                }
            } catch (failure: Throwable) {
                if (running.get()) onFailure(failure)
            } finally {
                running.set(false)
            }
        }
    }

    @Synchronized
    override fun close() {
        if (!running.getAndSet(false) && recorder == null) return
        val current = recorder
        recorder = null
        runCatching {
            if (current?.recordingState == AudioRecord.RECORDSTATE_RECORDING) current.stop()
        }
        val thread = worker
        worker = null
        if (thread != null && thread !== Thread.currentThread()) {
            runCatching { thread.join(1_500) }
        }
        runCatching { current?.release() }
    }
}
