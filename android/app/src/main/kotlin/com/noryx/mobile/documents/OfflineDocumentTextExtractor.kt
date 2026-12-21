package com.noryx.mobile.documents

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.util.Xml
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.text.PDFTextStripper
import org.xmlpull.v1.XmlPullParser
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.util.zip.ZipInputStream

/**
 * Bounded on-device extraction for text files, text-based PDFs and DOCX.
 *
 * Scanned PDFs are not OCR'd. Old .doc, .docm, encrypted PDFs and unsupported
 * formats are rejected instead of being mislabeled as understood text.
 */
class OfflineDocumentTextExtractor(context: Context) {
    private val app = context.applicationContext
    private val resolver: ContentResolver = app.contentResolver

    init {
        PDFBoxResourceLoader.init(app)
    }

    fun extract(uri: Uri): String {
        require(uri.scheme == ContentResolver.SCHEME_CONTENT)
        val mime = resolver.getType(uri).orEmpty().lowercase()
        val name = queryDisplayName(uri).orEmpty().lowercase()
        val bytes = readBounded(uri, MAX_INPUT_BYTES)
        try {
            return when {
                mime == "application/pdf" || name.endsWith(".pdf") -> extractPdf(bytes)
                mime.contains("wordprocessingml") || name.endsWith(".docx") -> extractDocx(bytes)
                mime.startsWith("text/") ||
                    mime == "application/json" ||
                    mime == "application/xml" ||
                    mime == "application/rtf" ||
                    name.endsWith(".txt") ||
                    name.endsWith(".md") ||
                    name.endsWith(".csv") ||
                    name.endsWith(".json") ||
                    name.endsWith(".xml") -> decodeUtf8(bytes)
                else -> throw IllegalArgumentException(
                    "Unsupported document type. Supported: text, PDF, and DOCX."
                )
            }.take(MAX_EXTRACTED_CHARACTERS)
        } finally {
            bytes.fill(0)
        }
    }

    private fun extractPdf(bytes: ByteArray): String {
        val document = PDDocument.load(ByteArrayInputStream(bytes))
        document.use { pdf ->
            require(!pdf.isEncrypted) { "Password-protected PDFs are not supported" }
            require(pdf.numberOfPages in 1..MAX_PDF_PAGES) {
                "PDF page count exceeds the local extraction limit"
            }
            val stripper = PDFTextStripper().apply {
                startPage = 1
                endPage = pdf.numberOfPages
                sortByPosition = true
            }
            val text = stripper.getText(pdf)
            require(text.isNotBlank()) {
                "No selectable text was found. This PDF may be scanned; OCR is not enabled."
            }
            return text.take(MAX_EXTRACTED_CHARACTERS)
        }
    }

    private fun extractDocx(bytes: ByteArray): String {
        val output = StringBuilder()
        var totalUncompressed = 0L
        var entryCount = 0
        var foundDocumentBody = false
        ZipInputStream(ByteArrayInputStream(bytes)).use { zip ->
            while (true) {
                val entry = zip.nextEntry ?: break
                entryCount += 1
                require(entryCount <= MAX_DOCX_ENTRIES) { "DOCX archive contains too many entries" }
                val normalized = entry.name.replace('\\', '/')
                require(!normalized.startsWith("/") && normalized.split('/').none { it == ".." }) {
                    "Unsafe DOCX entry path"
                }
                if (normalized == "word/document.xml") {
                    foundDocumentBody = true
                    val xml = readZipEntryBounded(zip, MAX_DOCX_XML_BYTES) { count ->
                        totalUncompressed += count
                        require(totalUncompressed <= MAX_DOCX_TOTAL_UNCOMPRESSED) {
                            "DOCX expanded content exceeds limit"
                        }
                    }
                    output.append(extractWordXml(xml))
                    xml.fill(0)
                } else {
                    val scratch = ByteArray(8 * 1024)
                    while (true) {
                        val read = zip.read(scratch)
                        if (read < 0) break
                        if (read == 0) continue
                        totalUncompressed += read
                        require(totalUncompressed <= MAX_DOCX_TOTAL_UNCOMPRESSED) {
                            "DOCX expanded content exceeds limit"
                        }
                    }
                    scratch.fill(0)
                }
                zip.closeEntry()
            }
        }
        require(foundDocumentBody) { "DOCX does not contain word/document.xml" }
        require(output.isNotBlank()) { "DOCX contains no extractable text" }
        return output.toString().take(MAX_EXTRACTED_CHARACTERS)
    }

    private fun readZipEntryBounded(
        input: ZipInputStream,
        maximum: Int,
        onBytes: (Int) -> Unit,
    ): ByteArray {
        val out = ByteArrayOutputStream(minOf(maximum, 64 * 1024))
        val buffer = ByteArray(8 * 1024)
        var total = 0
        while (true) {
            val read = input.read(buffer)
            if (read < 0) break
            if (read == 0) continue
            total += read
            require(total <= maximum) { "DOCX XML part exceeds size limit" }
            onBytes(read)
            out.write(buffer, 0, read)
        }
        buffer.fill(0)
        return out.toByteArray()
    }

    private fun extractWordXml(xml: ByteArray): String {
        val parser = Xml.newPullParser()
        parser.setFeature(XmlPullParser.FEATURE_PROCESS_NAMESPACES, true)
        runCatching { parser.setFeature(XmlPullParser.FEATURE_PROCESS_DOCDECL, false) }
        parser.setInput(ByteArrayInputStream(xml), "UTF-8")
        val output = StringBuilder()
        var inTextNode = false
        var event = parser.eventType
        while (event != XmlPullParser.END_DOCUMENT) {
            when (event) {
                XmlPullParser.START_TAG -> {
                    when (parser.name) {
                        "t" -> inTextNode = true
                        "tab" -> output.append('\t')
                        "br", "cr" -> output.append('\n')
                    }
                }
                XmlPullParser.TEXT -> if (inTextNode) {
                    output.append(parser.text)
                    require(output.length <= MAX_EXTRACTED_CHARACTERS) {
                        "DOCX text exceeds extraction limit"
                    }
                }
                XmlPullParser.END_TAG -> when (parser.name) {
                    "t" -> inTextNode = false
                    "p" -> output.append('\n')
                }
            }
            event = parser.next()
        }
        return output.toString()
    }

    private fun readBounded(uri: Uri, maximum: Int): ByteArray {
        val output = ByteArrayOutputStream()
        resolver.openInputStream(uri)?.use { input ->
            val buffer = ByteArray(16 * 1024)
            var total = 0
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                if (count == 0) continue
                total += count
                require(total <= maximum) { "Document exceeds local extraction size limit" }
                output.write(buffer, 0, count)
            }
            buffer.fill(0)
        } ?: throw IOException("Unable to read the selected document")
        return output.toByteArray()
    }

    private fun queryDisplayName(uri: Uri): String? =
        resolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                    if (index >= 0) cursor.getString(index) else null
                } else null
            }

    private fun decodeUtf8(bytes: ByteArray): String =
        bytes.toString(Charsets.UTF_8)

    companion object {
        private const val MAX_INPUT_BYTES = 25 * 1024 * 1024
        private const val MAX_DOCX_XML_BYTES = 20 * 1024 * 1024
        private const val MAX_DOCX_TOTAL_UNCOMPRESSED = 50L * 1024 * 1024
        private const val MAX_DOCX_ENTRIES = 512
        private const val MAX_PDF_PAGES = 200
        private const val MAX_EXTRACTED_CHARACTERS = 300_000
    }
}
