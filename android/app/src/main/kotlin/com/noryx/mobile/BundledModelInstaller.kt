package com.noryx.mobile

import android.content.Context
import android.os.StatFs
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * Installs verified offline models packaged inside `assets/bundled_models/`
 * into `context.filesDir` (Flutter's `getApplicationSupportDirectory()`).
 *
 * Guarantees:
 * - Single background executor (never blocks UI or cold start)
 * - Idempotent: skips files already matching size + version/SHA-256 stamp
 * - Atomic `.tmp` copy with streaming SHA-256 check; fails closed on mismatch
 * - Never touches or overwrites user-imported models with different filenames
 * - Rejects path traversal in `targetRelPath`
 */
class BundledModelInstaller private constructor(context: Context) {
    private val appContext = context.applicationContext
    private val ioExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "NORYX-BundledModelInstaller").apply { isDaemon = true }
    }
    private val lock = Any()

    private data class BundledFileEntry(
        val assetPath: String,
        val targetRelPath: String,
        val sizeBytes: Long,
        val sha256: String,
    )

    private data class BundledModelEntry(
        val id: String,
        val role: String,
        val name: String,
        val files: List<BundledFileEntry>,
    )

    private data class BundledManifest(
        val bundleVersion: String,
        val totalBytes: Long,
        val models: List<BundledModelEntry>,
        val rawJson: String,
    )

    @Volatile private var bundleVersion: String = ""
    @Volatile private var installed: Boolean = false
    @Volatile private var installing: Boolean = false
    @Volatile private var progressBytes: Long = 0L
    @Volatile private var totalBytes: Long = 0L
    @Volatile private var currentModel: String = ""
    @Volatile private var errorMessage: String? = null
    @Volatile private var modelCount: Int = 0
    @Volatile private var exportedManifestPath: String? = null
    @Volatile private var manifestLoaded: Boolean = false

    companion object {
        private const val MANIFEST_ASSET_PATH = "bundled_models/manifest.json"
        private const val ASSET_PREFIX = "bundled_models/"
        private const val STAMP_FILE_NAME = ".bundled_models_state.json"
        private const val EXPORTED_MANIFEST_REL_PATH = "models/.bundled_manifest.json"
        private const val COPY_BUFFER_BYTES = 1024 * 1024
        private const val FREE_SPACE_HEADROOM_BYTES = 64L * 1024L * 1024L

        @Volatile private var singleton: BundledModelInstaller? = null

        fun get(context: Context): BundledModelInstaller {
            val existing = singleton
            if (existing != null) return existing
            return synchronized(this) {
                singleton ?: BundledModelInstaller(context).also { singleton = it }
            }
        }
    }

    fun getStatus(): Map<String, Any?> {
        ensureInitialStatusLoaded()
        return snapshotLocked()
    }

    /**
     * Starts an idempotent background install if not already running/installed,
     * returning the live status map immediately so callers can poll progress.
     */
    fun startInstallIfNeeded(baseDir: File = appContext.filesDir): Map<String, Any?> {
        synchronized(lock) {
            if (installing) {
                return snapshotLocked()
            }
            val manifest = readManifest()
            if (manifest == null) {
                manifestLoaded = true
                installed = false
                installing = false
                progressBytes = 0L
                totalBytes = 0L
                modelCount = 0
                currentModel = ""
                errorMessage = "No bundled model manifest found in this APK."
                return snapshotLocked()
            }

            manifestLoaded = true
            bundleVersion = manifest.bundleVersion
            totalBytes = manifest.totalBytes
            modelCount = manifest.models.size
            errorMessage = null
            exportManifestCopy(baseDir, manifest.rawJson)

            val stamp = readStamp(baseDir)
            if (areAllFilesPresentByStamp(baseDir, manifest, stamp)) {
                installed = true
                installing = false
                progressBytes = manifest.totalBytes
                currentModel = ""
                return snapshotLocked()
            }

            installed = false
            installing = true
            progressBytes = 0L
            currentModel = manifest.models.firstOrNull()?.name.orEmpty()

            val startedSnapshot = snapshotLocked()
            ioExecutor.execute { runInstall(baseDir, manifest) }
            return startedSnapshot
        }
    }

    private fun ensureInitialStatusLoaded() {
        synchronized(lock) {
            if (manifestLoaded || installing) return
            val manifest = readManifest()
            manifestLoaded = true
            if (manifest == null) {
                installed = false
                progressBytes = 0L
                totalBytes = 0L
                modelCount = 0
                currentModel = ""
                errorMessage = "No bundled model manifest found in this APK."
                return
            }
            bundleVersion = manifest.bundleVersion
            totalBytes = manifest.totalBytes
            modelCount = manifest.models.size
            exportManifestCopy(appContext.filesDir, manifest.rawJson)
            val stamp = readStamp(appContext.filesDir)
            if (areAllFilesPresentByStamp(appContext.filesDir, manifest, stamp)) {
                installed = true
                progressBytes = manifest.totalBytes
                currentModel = ""
                errorMessage = null
            }
        }
    }

    private fun snapshotLocked(): Map<String, Any?> = synchronized(lock) {
        mapOf(
            "bundleVersion" to bundleVersion,
            "installed" to installed,
            "installing" to installing,
            "progressBytes" to progressBytes,
            "totalBytes" to totalBytes,
            "currentModel" to currentModel,
            "error" to errorMessage,
            "modelCount" to modelCount,
            "manifestPath" to exportedManifestPath,
        )
    }

    private fun runInstall(baseDir: File, manifest: BundledManifest) {
        try {
            val canonicalRoot = baseDir.canonicalFile
            val stamp = readStamp(canonicalRoot)
            val stampFiles = stamp.optJSONObject("files") ?: JSONObject()

            val totalExpected = manifest.models.sumOf { model -> model.files.sumOf { it.sizeBytes } }
                .takeIf { it > 0L } ?: manifest.totalBytes
            synchronized(lock) {
                totalBytes = totalExpected
            }

            var bytesDone = 0L
            val missingBytes = computeMissingBytes(canonicalRoot, manifest, stamp, stampFiles)
            if (missingBytes > 0L) {
                canonicalRoot.mkdirs()
                val available = runCatching { StatFs(canonicalRoot.path).availableBytes }.getOrDefault(Long.MAX_VALUE)
                if (available < missingBytes + FREE_SPACE_HEADROOM_BYTES) {
                    val needMb = (missingBytes + FREE_SPACE_HEADROOM_BYTES) / (1024L * 1024L)
                    val availMb = available / (1024L * 1024L)
                    throw IllegalStateException(
                        "Not enough free storage to install offline models (need ~${needMb} MB, have ${availMb} MB)."
                    )
                }
            }

            val buffer = ByteArray(COPY_BUFFER_BYTES)
            for (model in manifest.models) {
                synchronized(lock) {
                    currentModel = model.name.ifBlank { model.id }
                }
                for (entry in model.files) {
                    val target = resolveSafeTarget(canonicalRoot, entry.targetRelPath)
                    if (isAlreadyVerified(target, entry, manifest.bundleVersion, stamp, stampFiles)) {
                        bytesDone += entry.sizeBytes
                        synchronized(lock) { progressBytes = bytesDone.coerceAtMost(totalExpected) }
                        continue
                    }

                    // If an identical file already exists without a matching stamp, adopt it without recopying.
                    if (target.isFile && target.length() == entry.sizeBytes && entry.sha256.isNotEmpty()) {
                        val existingSha = computeFileSha256(target, buffer)
                        if (existingSha.equals(entry.sha256, ignoreCase = true)) {
                            recordStampFile(canonicalRoot, manifest.bundleVersion, stamp, stampFiles, entry)
                            bytesDone += entry.sizeBytes
                            synchronized(lock) { progressBytes = bytesDone.coerceAtMost(totalExpected) }
                            continue
                        }
                    }

                    val parent = target.parentFile
                        ?: throw IllegalStateException("Invalid target directory for ${entry.targetRelPath}.")
                    if (!parent.exists() && !parent.mkdirs()) {
                        throw IllegalStateException("Could not create directory for ${entry.targetRelPath}.")
                    }

                    val tmpFile = File(parent, "${target.name}.tmp")
                    if (tmpFile.exists()) {
                        tmpFile.delete()
                    }
                    if (entry.sha256.length != 64) {
                        throw IllegalStateException("Missing or invalid SHA-256 checksum for ${entry.targetRelPath}.")
                    }

                    val digest = MessageDigest.getInstance("SHA-256")
                    var copied = 0L
                    try {
                        appContext.assets.open(resolveAssetPath(entry.assetPath)).use { input ->
                            FileOutputStream(tmpFile).use { output ->
                                while (true) {
                                    val read = input.read(buffer)
                                    if (read <= 0) break
                                    output.write(buffer, 0, read)
                                    digest.update(buffer, 0, read)
                                    copied += read
                                    synchronized(lock) {
                                        progressBytes = (bytesDone + copied).coerceAtMost(totalExpected)
                                    }
                                }
                                output.fd.sync()
                            }
                        }

                        if (copied != entry.sizeBytes) {
                            throw IllegalStateException(
                                "Bundled asset size mismatch for ${entry.targetRelPath} (expected ${entry.sizeBytes} B, got $copied B)."
                            )
                        }
                        val actualSha = digest.digest().joinToString("") { "%02x".format(it) }
                        if (!actualSha.equals(entry.sha256, ignoreCase = true)) {
                            throw IllegalStateException("SHA-256 verification failed for ${entry.targetRelPath}.")
                        }

                        atomicReplace(tmpFile, target)
                    } catch (error: Exception) {
                        runCatching { tmpFile.delete() }
                        throw error
                    }

                    recordStampFile(canonicalRoot, manifest.bundleVersion, stamp, stampFiles, entry)
                    bytesDone += entry.sizeBytes
                    synchronized(lock) { progressBytes = bytesDone.coerceAtMost(totalExpected) }
                }
            }

            exportManifestCopy(canonicalRoot, manifest.rawJson)
            synchronized(lock) {
                installed = true
                installing = false
                progressBytes = totalExpected
                currentModel = ""
                errorMessage = null
            }
        } catch (error: Exception) {
            synchronized(lock) {
                installed = false
                installing = false
                currentModel = ""
                errorMessage = error.message ?: error.javaClass.simpleName
            }
        }
    }

    private fun readManifest(): BundledManifest? {
        val raw = try {
            appContext.assets.open(MANIFEST_ASSET_PATH).bufferedReader(Charsets.UTF_8).use { it.readText() }
        } catch (_: Exception) {
            return null
        }
        val json = JSONObject(raw)
        val version = json.optString("bundleVersion", "1").trim().ifEmpty { "1" }
        val declaredTotal = json.optLong("totalBytes", 0L).coerceAtLeast(0L)
        val modelsArray = json.optJSONArray("models") ?: JSONArray()
        val models = mutableListOf<BundledModelEntry>()
        var computedTotal = 0L

        for (i in 0 until modelsArray.length()) {
            val m = modelsArray.optJSONObject(i) ?: continue
            val id = m.optString("id", "").trim()
            val role = m.optString("role", "").trim()
            val name = m.optString("name", id).trim()
            val filesArray = m.optJSONArray("files") ?: JSONArray()
            val files = mutableListOf<BundledFileEntry>()
            for (j in 0 until filesArray.length()) {
                val f = filesArray.optJSONObject(j) ?: continue
                val assetPath = f.optString("assetPath", "").trim()
                val targetRelPath = f.optString("targetRelPath", "").trim()
                val sizeBytes = f.optLong("sizeBytes", -1L)
                val sha256 = f.optString("sha256", "").trim().lowercase()
                if (assetPath.isEmpty() || targetRelPath.isEmpty() || sizeBytes < 0L) {
                    throw IllegalStateException("Malformed entry in bundled model manifest for '$id'.")
                }
                files.add(BundledFileEntry(assetPath, targetRelPath, sizeBytes, sha256))
                computedTotal += sizeBytes
            }
            if (files.isNotEmpty()) {
                models.add(BundledModelEntry(id = id, role = role, name = name, files = files))
            }
        }

        val finalTotal = if (computedTotal > 0L) computedTotal else declaredTotal
        return BundledManifest(
            bundleVersion = version,
            totalBytes = finalTotal,
            models = models,
            rawJson = raw,
        )
    }

    private fun exportManifestCopy(baseDir: File, rawJson: String) {
        runCatching {
            val outFile = File(baseDir, EXPORTED_MANIFEST_REL_PATH)
            outFile.parentFile?.mkdirs()
            val tmp = File(outFile.parentFile, "${outFile.name}.tmp")
            tmp.writeText(rawJson, Charsets.UTF_8)
            atomicReplace(tmp, outFile)
            exportedManifestPath = outFile.path
        }
    }

    private fun resolveAssetPath(raw: String): String {
        val cleaned = raw.replace('\\', '/').trimStart('/')
        return if (cleaned.startsWith(ASSET_PREFIX)) cleaned else "$ASSET_PREFIX$cleaned"
    }

    private fun resolveSafeTarget(canonicalRoot: File, rawRelPath: String): File {
        val normalized = rawRelPath.replace('\\', '/').trim()
        if (normalized.isEmpty() || normalized.startsWith("/") || normalized.contains("..")) {
            throw SecurityException("Unsafe target path in bundled manifest: $rawRelPath")
        }
        val candidate = File(canonicalRoot, normalized).canonicalFile
        val rootPrefix = canonicalRoot.path + File.separator
        if (!candidate.path.startsWith(rootPrefix)) {
            throw SecurityException("Target path escapes app storage: $rawRelPath")
        }
        return candidate
    }

    private fun readStamp(baseDir: File): JSONObject {
        val file = File(baseDir, STAMP_FILE_NAME)
        if (!file.isFile) return JSONObject()
        return runCatching { JSONObject(file.readText(Charsets.UTF_8)) }.getOrElse { JSONObject() }
    }

    private fun recordStampFile(
        baseDir: File,
        version: String,
        stamp: JSONObject,
        stampFiles: JSONObject,
        entry: BundledFileEntry,
    ) {
        stamp.put("bundleVersion", version)
        stampFiles.put(
            entry.targetRelPath,
            JSONObject()
                .put("sizeBytes", entry.sizeBytes)
                .put("sha256", entry.sha256),
        )
        stamp.put("files", stampFiles)
        val stampFile = File(baseDir, STAMP_FILE_NAME)
        val tmp = File(baseDir, "$STAMP_FILE_NAME.tmp")
        tmp.writeText(stamp.toString(), Charsets.UTF_8)
        atomicReplace(tmp, stampFile)
    }

    private fun isAlreadyVerified(
        target: File,
        entry: BundledFileEntry,
        bundleVersion: String,
        stamp: JSONObject,
        stampFiles: JSONObject,
    ): Boolean {
        if (!target.isFile || target.length() != entry.sizeBytes) return false
        if (stamp.optString("bundleVersion", "") != bundleVersion) return false
        val rec = stampFiles.optJSONObject(entry.targetRelPath) ?: return false
        return rec.optLong("sizeBytes", -1L) == entry.sizeBytes &&
            rec.optString("sha256", "").equals(entry.sha256, ignoreCase = true)
    }

    private fun areAllFilesPresentByStamp(
        baseDir: File,
        manifest: BundledManifest,
        stamp: JSONObject,
    ): Boolean {
        if (manifest.models.isEmpty()) return false
        val canonicalRoot = runCatching { baseDir.canonicalFile }.getOrElse { return false }
        val stampFiles = stamp.optJSONObject("files") ?: return false
        for (model in manifest.models) {
            for (entry in model.files) {
                val target = runCatching { resolveSafeTarget(canonicalRoot, entry.targetRelPath) }.getOrNull() ?: return false
                if (!isAlreadyVerified(target, entry, manifest.bundleVersion, stamp, stampFiles)) {
                    return false
                }
            }
        }
        return true
    }

    private fun computeMissingBytes(
        canonicalRoot: File,
        manifest: BundledManifest,
        stamp: JSONObject,
        stampFiles: JSONObject,
    ): Long {
        var missing = 0L
        for (model in manifest.models) {
            for (entry in model.files) {
                val target = resolveSafeTarget(canonicalRoot, entry.targetRelPath)
                if (!isAlreadyVerified(target, entry, manifest.bundleVersion, stamp, stampFiles)) {
                    missing += entry.sizeBytes
                }
            }
        }
        return missing
    }

    private fun computeFileSha256(file: File, buffer: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256")
        FileInputStream(file).use { input ->
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun atomicReplace(tmpFile: File, target: File) {
        if (tmpFile.renameTo(target)) return
        if (target.exists() && !target.delete()) {
            throw IllegalStateException("Could not replace existing file ${target.name}.")
        }
        if (!tmpFile.renameTo(target)) {
            throw IllegalStateException("Could not move verified file into ${target.name}.")
        }
    }
}
