package com.noryx.mobile.voice

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import java.io.Closeable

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
