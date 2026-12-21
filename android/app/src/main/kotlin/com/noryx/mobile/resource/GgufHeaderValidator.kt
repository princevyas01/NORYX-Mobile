package com.noryx.mobile.resource

import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ConcurrentHashMap

/**
 * Bounded GGUF v2/v3 header validator for local model imports.
 * Verifies magic bytes, supported version, bounded tensor/metadata counts,
 * and basic structural sanity without loading tensor weights into RAM.
 */
object GgufHeaderValidator : GgufImportValidator {
    private val MAGIC = byteArrayOf('G'.code.toByte(), 'G'.code.toByte(), 'U'.code.toByte(), 'F'.code.toByte())
    private const val MAX_TENSOR_COUNT = 200_000L
    private const val MAX_METADATA_COUNT = 100_000L
    private const val HEADER_BYTES = 24L

    override fun validate(file: File) {
        require(file.isFile && file.length() >= HEADER_BYTES) {
            "GGUF file is missing or too small to contain a valid header"
        }
        RandomAccessFile(file, "r").use { raf ->
            val header = ByteArray(HEADER_BYTES.toInt())
            raf.readFully(header)
            for (i in MAGIC.indices) {
                require(header[i] == MAGIC[i]) { "File is not a GGUF model (bad magic bytes)" }
            }
            val buffer = ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN)
            buffer.position(4)
            val version = buffer.int
            val tensorCount = buffer.long
            val metadataCount = buffer.long
            require(version == 2 || version == 3) {
                "Unsupported GGUF version $version (expected 2 or 3)"
            }
            require(tensorCount in 1..MAX_TENSOR_COUNT) {
                "GGUF tensor count out of bounds: $tensorCount"
            }
            require(metadataCount in 1..MAX_METADATA_COUNT) {
                "GGUF metadata count out of bounds: $metadataCount"
            }
        }
    }
}

/**
 * Tracks active local model leases so Model Manager refuses to delete a model
 * currently loaded for inference.
 */
object ModelLeaseRegistry : ModelRemovalGuard {
    private val activeLeases = ConcurrentHashMap<String, Int>()

    fun acquire(modelId: String) {
        activeLeases.compute(modelId) { _, count -> (count ?: 0) + 1 }
    }

    fun release(modelId: String) {
        activeLeases.computeIfPresent(modelId) { _, count -> if (count <= 1) null else count - 1 }
    }

    override fun unloadIfIdle(modelId: String): Boolean {
        return (activeLeases[modelId] ?: 0) == 0
    }
}
