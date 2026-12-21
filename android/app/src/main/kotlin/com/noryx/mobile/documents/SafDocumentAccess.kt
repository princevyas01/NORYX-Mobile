package com.noryx.mobile.documents

import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import com.noryx.mobile.database.LocalWorkspaceDatabase
import java.io.ByteArrayOutputStream
import java.io.IOException

/**
 * User-mediated Storage Access Framework access. No broad storage permission
 * is requested. Persisted URI grants are revoked when the user removes a file.
 */
class SafDocumentAccess(
    context: Context,
    private val database: LocalWorkspaceDatabase,
) {
    private val app = context.applicationContext
    private val resolver = app.contentResolver

    data class SelectedDocument(
        val uri: Uri,
        val displayName: String,
        val mimeType: String,
        val sizeBytes: Long?,
    )

    fun persistSelection(resultIntent: Intent): SelectedDocument {
        val uri = resultIntent.data ?: throw IllegalArgumentException("Document picker returned no URI")
        require(uri.scheme == ContentResolver.SCHEME_CONTENT) { "Only SAF content URIs are accepted" }
        val grantedFlags = resultIntent.flags and
            (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        require(grantedFlags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0) {
            "The document provider did not grant read access"
        }

        resolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        val mime = resolver.getType(uri) ?: "application/octet-stream"
        val metadata = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)
            ?.use { cursor ->
                if (!cursor.moveToFirst()) null else {
                    val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                    val name = if (nameIndex >= 0) cursor.getString(nameIndex) else null
                    val size = if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) cursor.getLong(sizeIndex) else null
                    name to size
                }
            }
        val name = metadata?.first?.takeIf { it.isNotBlank() } ?: uri.lastPathSegment ?: "document"
        val size = metadata?.second
        database.saveDocumentGrant(
            LocalWorkspaceDatabase.DocumentGrant(
                uri = uri.toString(),
                displayName = name.take(500),
                mimeType = mime.take(200),
                sizeBytes = size,
                persistedAtEpochMs = System.currentTimeMillis(),
            )
        )
        return SelectedDocument(uri, name, mime, size)
    }

    /**
     * Reads bounded UTF-8 text only. PDFs and binary documents need a separately
     * reviewed parser; they are intentionally not treated as plain text here.
     */
    @Throws(IOException::class)
    fun readTextPreview(uri: Uri, maxBytes: Int = DEFAULT_MAX_TEXT_BYTES): String {
        require(uri.scheme == ContentResolver.SCHEME_CONTENT)
        require(maxBytes in 1..MAX_TEXT_BYTES)
        val mime = resolver.getType(uri).orEmpty().lowercase()
        require(
            mime.startsWith("text/") ||
                mime == "application/json" ||
                mime == "application/xml" ||
                mime == "application/rtf"
        ) { "This document type requires a dedicated parser; no binary-to-text conversion is attempted" }

        val output = ByteArrayOutputStream(minOf(maxBytes, 16 * 1024))
        resolver.openInputStream(uri)?.use { input ->
            val buffer = ByteArray(8 * 1024)
            var total = 0
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                if (count == 0) continue
                total += count
                require(total <= maxBytes) { "Text document exceeds preview size limit" }
                output.write(buffer, 0, count)
            }
        } ?: throw IOException("Unable to open document URI")
        return output.toByteArray().toString(Charsets.UTF_8)
    }

    fun remove(uri: Uri): Boolean {
        require(uri.scheme == ContentResolver.SCHEME_CONTENT)
        val wasStored = database.deleteDocumentGrant(uri.toString())
        runCatching {
            resolver.releasePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        return wasStored
    }

    companion object {
        const val DEFAULT_MAX_TEXT_BYTES = 1_048_576
        const val MAX_TEXT_BYTES = 4_194_304
    }
}
