package com.noryx.mobile.resource

import java.io.Closeable
import java.io.File
import java.io.RandomAccessFile

/**
 * Adapter boundary for the official llama.cpp Android binding.
 *
 * The real llama.android sample API is deliberately injected through
 * LlamaAndroidPort because upstream binding APIs evolve. Antigravity must
 * vendor/pin the upstream Android sample and implement this narrow port
 * against that exact revision. This class does not pretend to perform native
 * inference without the linked engine.
 */
class LlamaCppModelBackend(
    private val metadataReader: GgufMetadataReader,
    private val llama: LlamaAndroidPort,
    private val config: RuntimeConfig = RuntimeConfig(),
) : ModelRuntimeCoordinator.ModelBackend {

    data class RuntimeConfig(
        val contextTokens: Int = 4096,
        val maxOutputTokens: Int = 512,
        val cpuThreads: Int = maxOf(1, Runtime.getRuntime().availableProcessors() - 2),
        val maxPromptCharacters: Int = 24_000,
    ) {
        init {
            require(contextTokens in 512..16_384)
            require(maxOutputTokens in 16..contextTokens)
            require(cpuThreads in 1..32)
            require(maxPromptCharacters in 256..100_000)
        }
    }

    data class GgufMetadata(
        val version: Int,
        val tensorCount: Long,
        val metadataEntryCount: Long,
        val architecture: String,
        val displayName: String?,
        val contextLength: Long?,
    )

    interface GgufMetadataReader {
        /** Must parse GGUF metadata with the pinned upstream GGUF reader. */
        fun inspect(file: File): GgufMetadata
    }

    interface LlamaAndroidPort {
        fun load(
            modelFile: File,
            contextTokens: Int,
            cpuThreads: Int,
            maxOutputTokens: Int,
        ): Session

        interface Session : Closeable {
            /** Runs local inference only; no remote fallback or network access. */
            fun generate(prompt: String): String
        }
    }

    override fun load(
        file: File,
        role: ModelAdmissionPolicy.ModelRole,
    ): ModelRuntimeCoordinator.RuntimeHandle {
        require(role == ModelAdmissionPolicy.ModelRole.LOCAL_LLM) {
            "llama.cpp backend accepts only LOCAL_LLM models"
        }
        require(file.isFile && file.length() >= GGUF_HEADER_BYTES)
        val header = GgufHeaderVerifier.read(file)
        require(header.version in SUPPORTED_GGUF_VERSIONS) {
            "Unsupported GGUF version ${header.version}"
        }
        val metadata = metadataReader.inspect(file)
        require(metadata.version == header.version)
        require(metadata.tensorCount == header.tensorCount)
        require(metadata.metadataEntryCount == header.metadataEntryCount)
        require(metadata.architecture.isNotBlank() && metadata.architecture.length <= 96)
        require(metadata.tensorCount in 1..MAX_TENSORS)
        require(metadata.metadataEntryCount in 1..MAX_METADATA_ENTRIES)
        require(metadata.contextLength == null || metadata.contextLength in config.contextTokens.toLong()..1_000_000L) {
            "Configured context exceeds the model-declared context length"
        }

        val session = llama.load(
            modelFile = file,
            contextTokens = config.contextTokens,
            cpuThreads = config.cpuThreads,
            maxOutputTokens = config.maxOutputTokens,
        )
        return object : ModelRuntimeCoordinator.RuntimeHandle {
            @Volatile private var closed = false
            private val lock = Any()

            override fun infer(input: String): String = synchronized(lock) {
                check(!closed) { "llama.cpp model session is closed" }
                require(input.isNotBlank() && input.length <= config.maxPromptCharacters)
                session.generate(input).also {
                    require(it.length <= MAX_OUTPUT_CHARACTERS) {
                        "llama.cpp output exceeded the configured character limit"
                    }
                }
            }

            override fun close() = synchronized(lock) {
                if (!closed) {
                    closed = true
                    session.close()
                }
            }
        }
    }

    companion object {
        private const val GGUF_HEADER_BYTES = 24L
        private val SUPPORTED_GGUF_VERSIONS = 2..3
        private const val MAX_TENSORS = 1_000_000L
        private const val MAX_METADATA_ENTRIES = 1_000_000L
        private const val MAX_OUTPUT_CHARACTERS = 200_000
    }
}


/**
 * Strict import-time GGUF validator. The app must inject a metadata reader
 * implemented against its pinned llama.cpp Android revision. A header-only
 * check is deliberately insufficient because it does not validate tensor and
 * metadata records or architecture names.
 */
class StrictGgufImportValidator(
    private val metadataReader: LlamaCppModelBackend.GgufMetadataReader,
) : GgufImportValidator {
    override fun validate(file: File) {
        require(file.isFile && file.length() >= 24L)
        val header = GgufHeaderVerifier.read(file)
        val metadata = metadataReader.inspect(file)
        require(metadata.version == header.version)
        require(metadata.tensorCount == header.tensorCount)
        require(metadata.metadataEntryCount == header.metadataEntryCount)
        require(metadata.architecture.isNotBlank() && metadata.architecture.length <= 96)
        require(metadata.tensorCount in 1..1_000_000L)
        require(metadata.metadataEntryCount in 1..1_000_000L)
        require(metadata.contextLength == null || metadata.contextLength in 128L..1_000_000L)
    }
}

/** Validates only the fixed 24-byte GGUF header; metadata requires upstream reader. */
object GgufHeaderVerifier {
    data class Header(
        val version: Int,
        val tensorCount: Long,
        val metadataEntryCount: Long,
    )

    fun read(file: File): Header {
        require(file.isFile && file.length() >= 24L)
        RandomAccessFile(file, "r").use { input ->
            val magic = ByteArray(4)
            input.readFully(magic)
            require(magic.contentEquals(byteArrayOf(0x47, 0x47, 0x55, 0x46))) {
                "Selected file is not a GGUF model"
            }
            val versionRaw = readUnsignedIntLe(input)
            require(versionRaw in 2L..3L) { "Unsupported GGUF version $versionRaw" }
            val version = versionRaw.toInt()
            val tensors = readLongLe(input)
            val metadata = readLongLe(input)
            require(tensors in 1..1_000_000L)
            require(metadata in 1..1_000_000L)
            return Header(version, tensors, metadata)
        }
    }

    private fun readUnsignedIntLe(input: RandomAccessFile): Long {
        val b = ByteArray(4)
        input.readFully(b)
        return (b[0].toLong() and 0xff) or
            ((b[1].toLong() and 0xff) shl 8) or
            ((b[2].toLong() and 0xff) shl 16) or
            ((b[3].toLong() and 0xff) shl 24)
    }

    private fun readLongLe(input: RandomAccessFile): Long {
        val b = ByteArray(8)
        input.readFully(b)
        return (0 until 8).fold(0L) { value, index ->
            value or ((b[index].toLong() and 0xff) shl (index * 8))
        }
    }
}
