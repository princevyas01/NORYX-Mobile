package android.media
class AudioFormat {
    class Builder {
        fun setSampleRate(v: Int) = this
        fun setChannelMask(v: Int) = this
        fun setEncoding(v: Int) = this
        fun build() = AudioFormat()
    }
    companion object { const val CHANNEL_IN_MONO = 16; const val ENCODING_PCM_16BIT = 2 }
}
class AudioRecord {
    val state: Int = STATE_INITIALIZED
    val recordingState: Int = RECORDSTATE_RECORDING
    fun startRecording() {}
    fun read(data: ShortArray, offset: Int, size: Int, mode: Int): Int = size
    fun stop() {}
    fun release() {}
    class Builder {
        fun setAudioSource(v: Int) = this
        fun setAudioFormat(v: AudioFormat) = this
        fun setBufferSizeInBytes(v: Int) = this
        fun build() = AudioRecord()
    }
    companion object {
        const val STATE_INITIALIZED = 1
        const val RECORDSTATE_RECORDING = 3
        const val READ_BLOCKING = 0
        fun getMinBufferSize(rate: Int, channel: Int, encoding: Int) = 4096
    }
}
class MediaRecorder { object AudioSource { const val VOICE_RECOGNITION = 6 } }
