package com.noryx.mobile.cloud

import android.content.Context
import android.util.AtomicFile
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties

/**
 * Small encrypted secret store backed by a non-exportable Android Keystore key.
 * It is for user-provided credentials only; never log values or include this
 * directory in backups/source packages.
 */
class AndroidSecretVault(context: Context) {
    private val directory = File(context.applicationContext.filesDir, "secret_vault").apply {
        check(isDirectory || mkdirs()) { "Cannot create secret vault directory" }
    }
    private val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }

    @Synchronized
    fun put(name: String, secret: CharArray) {
        validateName(name)
        require(secret.isNotEmpty() && secret.size <= MAX_SECRET_CHARS)
        val plaintext = String(secret).toByteArray(Charsets.UTF_8)
        try {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
            cipher.updateAAD(aad(name))
            val ciphertext = cipher.doFinal(plaintext)
            val envelope = ByteArrayOutputStream().use { bytes ->
                DataOutputStream(bytes).use { output ->
                    output.writeInt(MAGIC)
                    output.writeInt(VERSION)
                    output.writeInt(cipher.iv.size)
                    output.write(cipher.iv)
                    output.writeInt(ciphertext.size)
                    output.write(ciphertext)
                }
                bytes.toByteArray()
            }
            val atomic = AtomicFile(file(name))
            var stream: FileOutputStream? = null
            try {
                stream = atomic.startWrite()
                stream.write(envelope)
                stream.fd.sync()
                atomic.finishWrite(stream)
                stream = null
            } catch (failure: Throwable) {
                if (stream != null) atomic.failWrite(stream)
                throw failure
            }
        } finally {
            plaintext.fill(0)
            secret.fill('\u0000')
        }
    }

    @Synchronized
    fun get(name: String): CharArray? {
        validateName(name)
        val target = file(name)
        if (!target.isFile) return null
        require(target.length() in 1..MAX_ENVELOPE_BYTES.toLong())
        val input = DataInputStream(ByteArrayInputStream(FileInputStream(target).use { it.readBytes() }))
        require(input.readInt() == MAGIC)
        require(input.readInt() == VERSION)
        val ivSize = input.readInt()
        require(ivSize == GCM_IV_BYTES)
        val iv = ByteArray(ivSize).also(input::readFully)
        val size = input.readInt()
        require(size in 16..MAX_SECRET_BYTES + 16)
        val encrypted = ByteArray(size).also(input::readFully)
        require(input.available() == 0)

        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(), GCMParameterSpec(GCM_TAG_BITS, iv))
        cipher.updateAAD(aad(name))
        val plaintext = cipher.doFinal(encrypted)
        return try {
            plaintext.toString(Charsets.UTF_8).toCharArray()
        } finally {
            plaintext.fill(0)
        }
    }

    @Synchronized
    fun delete(name: String): Boolean {
        validateName(name)
        val target = file(name)
        return !target.exists() || target.delete()
    }

    private fun getOrCreateKey(): SecretKey {
        (keyStore.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        generator.init(
            KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setRandomizedEncryptionRequired(true)
                .setUserAuthenticationRequired(false)
                .build()
        )
        return generator.generateKey()
    }

    private fun file(name: String) = File(directory, "$name.secret")
    private fun aad(name: String) = "NORYX-SECRET:$VERSION:$name".toByteArray(Charsets.UTF_8)
    private fun validateName(name: String) {
        require(NAME.matches(name)) { "Invalid secret name" }
    }

    companion object {
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val KEY_ALIAS = "com.noryx.mobile.secret-vault.v1"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val MAGIC = 0x4E595356
        private const val VERSION = 1
        private const val GCM_IV_BYTES = 12
        private const val GCM_TAG_BITS = 128
        private const val MAX_SECRET_CHARS = 4_096
        private const val MAX_SECRET_BYTES = 16 * 1024
        private const val MAX_ENVELOPE_BYTES = MAX_SECRET_BYTES + 128
        private val NAME = Regex("^[a-z][a-z0-9_.-]{0,63}$")
    }
}
