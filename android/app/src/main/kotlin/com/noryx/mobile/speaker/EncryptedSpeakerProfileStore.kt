package com.noryx.mobile.speaker

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.KeyStore
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Per-profile encrypted embedding storage.
 *
 * This stores embeddings only. It does not authenticate an owner, authorize
 * actions, retain raw audio, or select/execute an embedding model.
 *
 * A separate Android Keystore AES key is created for each profile so that
 * profile deletion also deletes that profile's key. The profile payload is
 * AES-256-GCM authenticated with its UUID and format version as AAD.
 */
class EncryptedSpeakerProfileStore(context: Context) {
    data class Profile(
        val profileId: String,
        val engineId: String,
        val modelSha256: String,
        val createdAtEpochMs: Long,
        val embedding: FloatArray,
    )

    private val appContext = context.applicationContext
    private val directory = File(appContext.filesDir, "speaker_profiles").apply {
        check(exists() || mkdirs()) { "Unable to create private speaker profile directory" }
    }
    private val keyStore: KeyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }

    @Synchronized
    fun save(profile: Profile) {
        val id = canonicalId(profile.profileId)
        validate(profile)
        val key = getOrCreateKey(keyAlias(id))
        val plaintext = encode(profile.copy(profileId = id))
        require(plaintext.size <= MAX_PROFILE_BYTES) { "Speaker profile exceeds the size limit" }

        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key)
        cipher.updateAAD(aad(id))
        val ciphertext = cipher.doFinal(plaintext)

        val envelope = ByteArrayOutputStream().use { bytes ->
            DataOutputStream(bytes).use { output ->
                output.writeInt(MAGIC)
                output.writeInt(FORMAT_VERSION)
                output.writeInt(cipher.iv.size)
                output.write(cipher.iv)
                output.writeInt(ciphertext.size)
                output.write(ciphertext)
            }
            bytes.toByteArray()
        }
        require(envelope.size <= MAX_PROFILE_BYTES + 128)

        val target = profileFile(id)
        val atomic = AtomicFile(target)
        var stream: FileOutputStream? = null
        try {
            stream = atomic.startWrite()
            stream.write(envelope)
            stream.fd.sync()
            atomic.finishWrite(stream)
            stream = null
        } catch (error: Throwable) {
            if (stream != null) atomic.failWrite(stream)
            throw error
        }
    }

    @Synchronized
    fun load(profileId: String): Profile? {
        val id = canonicalId(profileId)
        val file = profileFile(id)
        if (!file.exists()) return null
        require(file.isFile && file.length() in 1..(MAX_PROFILE_BYTES + 128).toLong()) {
            "Invalid encrypted profile file"
        }

        val envelope = FileInputStream(file).use { it.readBytes() }
        val input = DataInputStream(ByteArrayInputStream(envelope))
        require(input.readInt() == MAGIC) { "Unknown profile envelope" }
        require(input.readInt() == FORMAT_VERSION) { "Unsupported profile format" }
        val ivLength = input.readInt()
        require(ivLength == GCM_IV_BYTES) { "Invalid GCM nonce length" }
        val iv = ByteArray(ivLength)
        input.readFully(iv)
        val cipherLength = input.readInt()
        require(cipherLength in 16..(MAX_PROFILE_BYTES + 16)) { "Invalid ciphertext length" }
        val ciphertext = ByteArray(cipherLength)
        input.readFully(ciphertext)
        require(input.available() == 0) { "Trailing encrypted profile bytes" }

        val key = keyStore.getKey(keyAlias(id), null) as? SecretKey
            ?: throw SecurityException("Speaker profile key is missing")
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, iv))
        cipher.updateAAD(aad(id))
        val plaintext = cipher.doFinal(ciphertext)
        return decode(plaintext).also { require(it.profileId == id) { "Profile identity mismatch" } }
    }

    @Synchronized
    fun listProfileIds(): List<String> = directory.listFiles()
        .orEmpty()
        .asSequence()
        .filter { it.isFile && it.name.endsWith(PROFILE_SUFFIX) }
        .mapNotNull { file ->
            val candidate = file.name.removeSuffix(PROFILE_SUFFIX)
            runCatching { canonicalId(candidate) }.getOrNull()
        }
        .sorted()
        .toList()

    /**
     * Deletes the encrypted record and its unique Keystore key.
     * File deletion alone is not reported as complete if key deletion fails.
     */
    @Synchronized
    fun delete(profileId: String): Boolean {
        val id = canonicalId(profileId)
        val file = profileFile(id)
        val fileDeleted = !file.exists() || file.delete()
        if (!fileDeleted) return false
        if (keyStore.containsAlias(keyAlias(id))) {
            keyStore.deleteEntry(keyAlias(id))
        }
        return !keyStore.containsAlias(keyAlias(id))
    }

    @Synchronized
    fun deleteAll(): Boolean {
        var success = true
        listProfileIds().forEach { id ->
            if (!delete(id)) success = false
        }
        // Also remove orphaned keys from an interrupted first-write operation.
        val aliases = keyStore.aliases()
        while (aliases.hasMoreElements()) {
            val alias = aliases.nextElement()
            if (alias.startsWith(KEY_ALIAS_PREFIX)) {
                runCatching { keyStore.deleteEntry(alias) }
                    .onFailure { success = false }
            }
        }
        return success && keyStore.aliases().asSequence().none { it.startsWith(KEY_ALIAS_PREFIX) }
    }

    private fun getOrCreateKey(alias: String): SecretKey {
        (keyStore.getKey(alias, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        generator.init(
            KeyGenParameterSpec.Builder(
                alias,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setRandomizedEncryptionRequired(true)
                .setUserAuthenticationRequired(false)
                .build()
        )
        return generator.generateKey()
    }

    private fun validate(profile: Profile) {
        require(profile.engineId.isNotBlank() && profile.engineId.length <= 96)
        require(profile.modelSha256.matches(Regex("^[0-9a-f]{64}$")))
        require(profile.createdAtEpochMs >= 0L)
        require(profile.embedding.isNotEmpty() && profile.embedding.size <= MAX_EMBEDDING_DIMENSIONS)
        require(profile.embedding.all { it.isFinite() }) { "Embedding contains NaN or infinity" }
    }

    private fun encode(profile: Profile): ByteArray =
        ByteArrayOutputStream().use { bytes ->
            DataOutputStream(bytes).use { output ->
                output.writeInt(PROFILE_MAGIC)
                output.writeInt(FORMAT_VERSION)
                output.writeUTF(profile.profileId)
                output.writeUTF(profile.engineId)
                output.writeUTF(profile.modelSha256)
                output.writeLong(profile.createdAtEpochMs)
                output.writeInt(profile.embedding.size)
                profile.embedding.forEach(output::writeFloat)
            }
            bytes.toByteArray()
        }

    private fun decode(bytes: ByteArray): Profile {
        require(bytes.size <= MAX_PROFILE_BYTES)
        val input = DataInputStream(ByteArrayInputStream(bytes))
        require(input.readInt() == PROFILE_MAGIC)
        require(input.readInt() == FORMAT_VERSION)
        val id = canonicalId(input.readUTF())
        val engineId = input.readUTF().also { require(it.isNotBlank() && it.length <= 96) }
        val modelHash = input.readUTF().also { require(it.matches(Regex("^[0-9a-f]{64}$"))) }
        val createdAt = input.readLong().also { require(it >= 0L) }
        val count = input.readInt().also { require(it in 1..MAX_EMBEDDING_DIMENSIONS) }
        val embedding = FloatArray(count) { input.readFloat().also { value -> require(value.isFinite()) } }
        require(input.available() == 0) { "Trailing profile payload bytes" }
        return Profile(id, engineId, modelHash, createdAt, embedding)
    }

    private fun profileFile(id: String) = File(directory, "$id$PROFILE_SUFFIX")
    private fun keyAlias(id: String) = "$KEY_ALIAS_PREFIX$id"
    private fun aad(id: String) = "NORYX-SPEAKER-PROFILE:$FORMAT_VERSION:$id".toByteArray(Charsets.UTF_8)

    private fun canonicalId(value: String): String {
        val parsed = UUID.fromString(value)
        val canonical = parsed.toString()
        require(value.equals(canonical, ignoreCase = true)) { "Profile ID must be a UUID" }
        return canonical
    }

    companion object {
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val KEY_ALIAS_PREFIX = "com.noryx.mobile.speaker."
        private const val PROFILE_SUFFIX = ".nsp"
        private const val MAGIC = 0x4E595850 // NYXP
        private const val PROFILE_MAGIC = 0x4E595850
        private const val FORMAT_VERSION = 1
        private const val GCM_TAG_BITS = 128
        private const val GCM_IV_BYTES = 12
        private const val MAX_PROFILE_BYTES = 64 * 1024
        private const val MAX_EMBEDDING_DIMENSIONS = 8192
    }
}
