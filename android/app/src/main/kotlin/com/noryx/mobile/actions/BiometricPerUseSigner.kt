package com.noryx.mobile.actions

import androidx.fragment.app.FragmentActivity
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.Signature
import java.security.spec.ECGenParameterSpec

/**
 * Creates a device-auth proof cryptographically bound to the exact canonical
 * action digest. A successful biometric prompt alone is insufficient: the
 * authentication-per-use Keystore signature must also verify.
 */
class BiometricPerUseSigner {
    fun authenticate(
        activity: FragmentActivity,
        policy: ActionAuthorizationPolicy,
        actionDigestSha256: String,
        callback: (ActionAuthorizationPolicy.DeviceAuthProof?, String?) -> Unit,
    ) {
        require(actionDigestSha256.matches(Regex("^[0-9a-fA-F]{64}$")))
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val publicKey = keyStore.getCertificate(KEY_ALIAS)?.publicKey ?: run {
            generateKey()
            keyStore.getCertificate(KEY_ALIAS)?.publicKey
                ?: throw IllegalStateException("Keystore public key is unavailable")
        }

        val signer = Signature.getInstance(SIGNATURE_ALGORITHM)
        signer.initSign(keyStore.getKey(KEY_ALIAS, null) as java.security.PrivateKey)
        signer.update(actionDigestSha256.lowercase().toByteArray(Charsets.US_ASCII))

        val prompt = BiometricPrompt(
            activity,
            ContextCompat.getMainExecutor(activity),
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    callback(null, "Device authentication failed or was cancelled")
                }

                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    try {
                        val authenticatedSigner = result.cryptoObject?.signature
                            ?: throw SecurityException("Biometric result contained no Keystore signature")
                        val signatureBytes = authenticatedSigner.sign()
                        val verifier = Signature.getInstance(SIGNATURE_ALGORITHM)
                        verifier.initVerify(publicKey)
                        verifier.update(actionDigestSha256.lowercase().toByteArray(Charsets.US_ASCII))
                        if (!verifier.verify(signatureBytes)) {
                            throw SecurityException("Authentication signature did not verify")
                        }
                        callback(policy.deviceAuthProofForAdapter(actionDigestSha256.lowercase(), true), null)
                    } catch (_: Exception) {
                        callback(null, "Device-auth proof verification failed")
                    }
                }
            }
        )

        val promptInfo = BiometricPrompt.PromptInfo.Builder()
            .setTitle("Confirm sensitive NORYX action")
            .setSubtitle("Authenticate to approve this exact action")
            .setNegativeButtonText("Cancel")
            .setAllowedAuthenticators(androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_STRONG)
            .build()

        prompt.authenticate(promptInfo, BiometricPrompt.CryptoObject(signer))
    }

    private fun generateKey() {
        val generator = KeyPairGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_EC,
            ANDROID_KEYSTORE,
        )
        val builder = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY,
        )
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
            .setDigests(KeyProperties.DIGEST_SHA256)
            .setUserAuthenticationRequired(true)
            .setInvalidatedByBiometricEnrollment(true)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            builder.setUserAuthenticationParameters(
                0,
                KeyProperties.AUTH_BIOMETRIC_STRONG,
            )
        } else {
            @Suppress("DEPRECATION")
            builder.setUserAuthenticationValidityDurationSeconds(-1)
        }
        generator.initialize(builder.build())
        generator.generateKeyPair()
    }

    companion object {
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val KEY_ALIAS = "com.noryx.mobile.action-auth-per-use.v1"
        private const val SIGNATURE_ALGORITHM = "SHA256withECDSA"
    }
}
