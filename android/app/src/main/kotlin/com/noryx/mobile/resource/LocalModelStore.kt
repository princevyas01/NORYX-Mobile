package com.noryx.mobile.resource

import android.content.ContentResolver
import android.net.Uri
import android.util.AtomicFile
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest

/**
 * User-mediated, offline model import store.
 *
 * The UI must obtain a SAF document URI and pass it here. This class never
 * downloads a model. Only the private app copy is used by the runtime; SHA-256
 * is recomputed while copying and compared with the model manifest.
 */
class LocalModelStore(private val filesDir: File, private val resolver: ContentResolver) {
    data class ModelManifest(
        val modelId: String,
        val revision: String,
        val role: String,
        val expectedSha256: String,
        val licenseId: String,
        val sourceUrl: String,
        val attribution: String,
        val supportedAbis: Set<String>,
        val estimatedResidentBytes: Long,
        val estimatedPeakAdditionalBytes: Long,
        val licenseReviewed: Boolean,
    )

    data class ImportedModel(
        val modelId: String,
        val revision: String,
        val role: String,
        val sha256: String,
        val fileBytes: Long,
        val file: File,
        val licenseId: String,
        val sourceUrl: String,
        val attribution: String,
        val supportedAbis: Set<String>,
        val estimatedResidentBytes: Long,
        val estimatedPeakAdditionalBytes: Long,
        val licenseReviewed: Boolean,
    )

    private val modelDirectory = File(filesDir, "local_models").apply {
        check(isDirectory || mkdirs()) { "Could not create private model directory" }
    }
    private val registryFile = AtomicFile(File(modelDirectory, "registry.json"))

    @Synchronized
    fun import(uri: Uri, manifest: ModelManifest, maxBytes: Long = DEFAULT_MAX_MODEL_BYTES): ImportedModel {
        validateManifest(manifest)
        require(uri.scheme == ContentResolver.SCHEME_CONTENT) { "A SAF content URI is required" }
        require(maxBytes in 1..MAX_ALLOWED_MODEL_BYTES)

        val target = File(modelDirectory, "${manifest.expectedSha256}.model")
        if (target.exists()) {
            val digest = sha256(target)
            require(digest == manifest.expectedSha256) { "Existing model copy failed integrity verification" }
            return persistAndReturn(manifest, target, target.length())
        }

        val temporary = File(modelDirectory, ".${manifest.modelId}.${System.nanoTime()}.partial")
        var count = 0L
        val digest = MessageDigest.getInstance("SHA-256")
        try {
            val input = resolver.openInputStream(uri) ?: error("Document provider returned no input stream")
            input.use { source ->
                FileOutputStream(temporary).use { output ->
                    val buffer = ByteArray(1024 * 1024)
                    while (true) {
                        val read = source.read(buffer)
                        if (read < 0) break
                        if (read == 0) continue
                        count += read
                        require(count <= maxBytes) { "Model exceeds import size limit" }
                        digest.update(buffer, 0, read)
                        output.write(buffer, 0, read)
                    }
                    output.fd.sync()
                }
            }
            require(count > 0L) { "Model file is empty" }
            val actual = digest.digest().joinToString("") { "%02x".format(it) }
            require(actual == manifest.expectedSha256) { "Model SHA-256 does not match the manifest" }
            check(temporary.renameTo(target)) { "Atomic model-store rename failed" }
            return persistAndReturn(manifest, target, count)
        } catch (failure: Throwable) {
            temporary.delete()
            throw failure
        }
    }

    @Synchronized
    fun list(): List<ImportedModel> {
        val registryBase = File(modelDirectory, "registry.json")
        val registryBackup = File(modelDirectory, "registry.json.bak")
        if (!registryBase.exists() && !registryBackup.exists()) return emptyList()
        val root = try {
            registryFile.openRead().bufferedReader().use { JSONObject(it.readText()) }
        } catch (failure: Exception) {
            throw IllegalStateException("Local model registry is corrupt; refusing to treat it as empty", failure)
        }
        val array = root.optJSONArray("models")
            ?: throw IllegalStateException("Local model registry has no models array")
        return buildList {
            for (index in 0 until array.length()) {
                val item = array.optJSONObject(index)
                    ?: throw IllegalStateException("Model registry contains a non-object entry")
                val hash = item.optString("sha256")
                require(hash.matches(SHA256)) { "Model registry contains an invalid SHA-256" }
                val file = File(modelDirectory, "$hash.model")
                require(file.isFile) { "Registered model file is missing: $hash" }
                add(
                    ImportedModel(
                        modelId = item.getString("modelId"),
                        revision = item.getString("revision"),
                        role = item.getString("role"),
                        sha256 = hash,
                        fileBytes = item.getLong("fileBytes"),
                        file = file,
                        licenseId = item.getString("licenseId"),
                        sourceUrl = item.getString("sourceUrl"),
                        attribution = item.getString("attribution"),
                        supportedAbis = item.getJSONArray("supportedAbis").let { values ->
                            buildSet { for (i in 0 until values.length()) add(values.getString(i)) }
                        },
                        estimatedResidentBytes = item.getLong("estimatedResidentBytes"),
                        estimatedPeakAdditionalBytes = item.getLong("estimatedPeakAdditionalBytes"),
                        licenseReviewed = item.getBoolean("licenseReviewed"),
                    )
                )
            }
        }
    }

    @Synchronized
    fun remove(modelId: String): Boolean {
        require(MODEL_ID.matches(modelId))
        val previous = list()
        val removed = previous.firstOrNull { it.modelId == modelId } ?: return false
        val remaining = previous.filterNot { it.modelId == modelId }
        rewriteRegistry(remaining)
        // Delete a content-addressed model only if no other registry item points to it.
        // The removed entry must be captured before writing the reduced registry.
        if (remaining.none { it.sha256 == removed.sha256 }) {
            check(!removed.file.exists() || removed.file.delete()) {
                "Registry entry was removed but the unreferenced model file could not be deleted"
            }
        }
        return true
    }

    private fun persistAndReturn(manifest: ModelManifest, file: File, size: Long): ImportedModel {
        val previous = list()
        val existing = previous.filterNot { it.modelId == manifest.modelId }
        val imported = ImportedModel(
            modelId = manifest.modelId,
            revision = manifest.revision,
            role = manifest.role,
            sha256 = manifest.expectedSha256,
            fileBytes = size,
            file = file,
            licenseId = manifest.licenseId,
            sourceUrl = manifest.sourceUrl,
            attribution = manifest.attribution,
            supportedAbis = manifest.supportedAbis,
            estimatedResidentBytes = manifest.estimatedResidentBytes,
            estimatedPeakAdditionalBytes = manifest.estimatedPeakAdditionalBytes,
            licenseReviewed = manifest.licenseReviewed,
        )
        val updated = existing + imported
        rewriteRegistry(updated)
        val referencedHashes = updated.map { it.sha256 }.toSet()
        previous.asSequence().filter { it.sha256 !in referencedHashes }.forEach { orphan ->
            runCatching { orphan.file.delete() }
        }
        return imported
    }

    private fun rewriteRegistry(models: List<ImportedModel>) {
        val json = JSONObject().put("schemaVersion", 1).put(
            "models",
            JSONArray().apply {
                models.forEach { model ->
                    put(
                        JSONObject()
                            .put("modelId", model.modelId)
                            .put("revision", model.revision)
                            .put("role", model.role)
                            .put("sha256", model.sha256)
                            .put("fileBytes", model.fileBytes)
                            .put("licenseId", model.licenseId)
                            .put("sourceUrl", model.sourceUrl)
                            .put("attribution", model.attribution)
                            .put("supportedAbis", JSONArray(model.supportedAbis.sorted()))
                            .put("estimatedResidentBytes", model.estimatedResidentBytes)
                            .put("estimatedPeakAdditionalBytes", model.estimatedPeakAdditionalBytes)
                            .put("licenseReviewed", model.licenseReviewed)
                    )
                }
            }
        )
        val stream = registryFile.startWrite()
        try {
            stream.write(json.toString().toByteArray(Charsets.UTF_8))
            stream.fd.sync()
            registryFile.finishWrite(stream)
        } catch (failure: Throwable) {
            registryFile.failWrite(stream)
            throw failure
        }
    }

    private fun validateManifest(manifest: ModelManifest) {
        require(MODEL_ID.matches(manifest.modelId))
        require(manifest.revision.isNotBlank() && manifest.revision.length <= 128)
        require(ROLE.matches(manifest.role))
        require(manifest.expectedSha256.matches(SHA256))
        require(manifest.licenseId.isNotBlank() && manifest.licenseId.length <= 100)
        require(manifest.sourceUrl.startsWith("https://"))
        require(manifest.attribution.length <= 2_000)
        require(manifest.supportedAbis.isNotEmpty() && manifest.supportedAbis.all { ABI.matches(it) })
        require(manifest.estimatedResidentBytes >= 0L && manifest.estimatedPeakAdditionalBytes > 0L)
    }

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(1024 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                if (read > 0) digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    companion object {
        private const val DEFAULT_MAX_MODEL_BYTES = 8L * 1024 * 1024 * 1024
        private const val MAX_ALLOWED_MODEL_BYTES = 32L * 1024 * 1024 * 1024
        private val MODEL_ID = Regex("^[A-Za-z0-9._-]{1,96}$")
        private val ROLE = Regex("^[A-Za-z0-9._-]{1,48}$")
        private val ABI = Regex("^[A-Za-z0-9._-]{1,32}$")
        private val SHA256 = Regex("^[0-9a-f]{64}$")
    }
}
