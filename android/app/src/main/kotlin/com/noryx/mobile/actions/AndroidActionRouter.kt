package com.noryx.mobile.actions

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.net.Uri
import android.provider.ContactsContract
import androidx.core.content.ContextCompat
import com.noryx.mobile.database.LocalWorkspaceDatabase
import com.noryx.mobile.reminders.ReminderScheduler
import com.noryx.mobile.cloud.GmailRestClient
import org.json.JSONObject

/**
 * Narrow native action router. It consumes the frozen, one-use payload issued
 * by ActionAuthorizationPolicy and uses only explicit Android intents or
 * local database operations. It never silently sends SMS/email or places calls.
 */
class AndroidActionRouter(
    context: Context,
    private val database: LocalWorkspaceDatabase,
    private val reminderScheduler: ReminderScheduler,
    private val allowedPackages: Set<String>,
    private val gmailClient: GmailRestClient? = null,
) {
    data class ContactCandidate(val contactId: Long, val displayName: String, val phoneNumber: String)

    sealed class Result {
        data class Launched(val action: String) : Result()
        data class NoteCreated(val id: String) : Result()
        data class ReminderCreated(val id: String, val precision: ReminderScheduler.Precision) : Result()
        data class TorchChanged(val enabled: Boolean) : Result()
        data class Contacts(val candidates: List<ContactCandidate>) : Result()
        data class Rejected(val reason: String) : Result()
    }

    private val app = context.applicationContext
    private val cameraManager = app.getSystemService(CameraManager::class.java)

    init {
        require(allowedPackages.all { it.matches(PACKAGE_NAME) })
    }

    fun executeOnce(payload: ActionAuthorizationPolicy.AuthorizedActionPayload): Result {
        val bytes = try {
            payload.openStream().use { input ->
                val out = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(4 * 1024)
                var total = 0
                while (true) {
                    val n = input.read(buffer)
                    if (n < 0) break
                    total += n
                    if (total > ActionAuthorizationPolicy.MAX_PAYLOAD_BYTES) {
                        return Result.Rejected("Action payload exceeds limit")
                    }
                    out.write(buffer, 0, n)
                }
                out.toByteArray()
            }
        } catch (_: Exception) {
            return Result.Rejected("Action permit expired, invalid, or already consumed")
        }

        val json = try {
            JSONObject(bytes.toString(Charsets.UTF_8))
        } catch (_: Exception) {
            return Result.Rejected("Action payload is not valid JSON")
        }
        return try {
            when (json.getString("kind")) {
                "OPEN_APP" -> openApp(json.getString("packageName"))
                "DIAL_CONTACT" -> dial(json.getString("phoneNumber"))
                "SEND_MESSAGE" -> composeSms(
                    json.getString("phoneNumber"),
                    json.optString("body", ""),
                )
                "SEND_EMAIL" -> {
                    if (json.optString("provider") == "GMAIL") {
                        val client = gmailClient
                            ?: return Result.Rejected("Gmail OAuth is not connected")
                        val sentId = client.sendAuthorizedDraftAction(json)
                        Result.Launched("GMAIL_SENT:$sentId")
                    } else {
                        composeEmail(
                            json.getString("email"),
                            json.optString("subject", ""),
                            json.optString("body", ""),
                        )
                    }
                }
                "TORCH_ON" -> setTorch(true)
                "TORCH_OFF" -> setTorch(false)
                "CREATE_NOTE" -> createNote(json.getString("title"), json.optString("body", ""))
                "CREATE_REMINDER" -> createReminder(json)
                else -> Result.Rejected("Action kind is not implemented by this allowlisted router")
            }
        } catch (failure: GmailRestClient.GmailSendOutcomeUnknownException) {
            Result.Rejected(
                "Email send outcome is unknown. Check the Gmail Sent folder before retrying.",
            )
        } catch (failure: SecurityException) {
            Result.Rejected("Android permission or device policy denied this action")
        } catch (failure: Exception) {
            Result.Rejected("Action failed: ${failure.javaClass.simpleName}")
        } finally {
            bytes.fill(0)
        }
    }

    /** Contacts are only resolved after READ_CONTACTS was granted by the UI. */
    fun searchContacts(name: String, limit: Int = 10): Result {
        require(name.isNotBlank() && name.length <= 100 && limit in 1..20)
        if (ContextCompat.checkSelfPermission(app, Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) {
            return Result.Rejected("READ_CONTACTS permission is required")
        }
        val candidates = mutableListOf<ContactCandidate>()
        val uri = ContactsContract.CommonDataKinds.Phone.CONTENT_URI
        val projection = arrayOf(
            ContactsContract.CommonDataKinds.Phone.CONTACT_ID,
            ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
            ContactsContract.CommonDataKinds.Phone.NUMBER,
        )
        app.contentResolver.query(
            uri,
            projection,
            "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME} LIKE ?",
            arrayOf("%${name.replace("%", "\\%").replace("_", "\\_")}%"),
            "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME} COLLATE NOCASE ASC",
        )?.use { cursor ->
            while (cursor.moveToNext() && candidates.size < limit) {
                val candidate = ContactCandidate(
                    cursor.getLong(0),
                    cursor.getString(1).orEmpty(),
                    cursor.getString(2).orEmpty(),
                )
                if (candidate.phoneNumber.isNotBlank()) candidates += candidate
            }
        }
        return Result.Contacts(candidates)
    }

    private fun openApp(packageName: String): Result {
        require(packageName in allowedPackages) { "Application is not allowlisted" }
        val intent = app.packageManager.getLaunchIntentForPackage(packageName)
            ?: return Result.Rejected("Allowlisted application is not installed")
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        app.startActivity(intent)
        return Result.Launched("OPEN_APP")
    }

    private fun dial(number: String): Result {
        val safe = normalizePhone(number) ?: return Result.Rejected("Invalid phone number")
        launch(Intent(Intent.ACTION_DIAL, Uri.fromParts("tel", safe, null)))
        return Result.Launched("ANDROID_DIALER")
    }

    private fun composeSms(number: String, body: String): Result {
        val safe = normalizePhone(number) ?: return Result.Rejected("Invalid phone number")
        require(body.length <= 5_000)
        val intent = Intent(Intent.ACTION_SENDTO, Uri.fromParts("smsto", safe, null))
            .putExtra("sms_body", body)
        launch(intent)
        return Result.Launched("SMS_COMPOSER")
    }

    private fun composeEmail(address: String, subject: String, body: String): Result {
        require(address.length <= 320 && EMAIL.matches(address))
        require(subject.length <= 200 && body.length <= 10_000)
        val intent = Intent(Intent.ACTION_SENDTO, Uri.parse("mailto:${Uri.encode(address)}"))
            .putExtra(Intent.EXTRA_SUBJECT, subject)
            .putExtra(Intent.EXTRA_TEXT, body)
        launch(intent)
        return Result.Launched("EMAIL_COMPOSER")
    }

    private fun setTorch(enabled: Boolean): Result {
        if (ContextCompat.checkSelfPermission(app, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            return Result.Rejected("CAMERA permission is required to control the flashlight")
        }
        val cameraId = cameraManager.cameraIdList.firstOrNull { id ->
            cameraManager.getCameraCharacteristics(id)
                .get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
        } ?: return Result.Rejected("No camera flashlight is available")
        cameraManager.setTorchMode(cameraId, enabled)
        return Result.TorchChanged(enabled)
    }

    private fun createNote(title: String, body: String): Result {
        val note = database.createNote(title, body)
        return Result.NoteCreated(note.id)
    }

    private fun createReminder(json: JSONObject): Result {
        val reminder = database.createReminder(
            title = json.getString("title"),
            details = json.optString("details", ""),
            dueAtEpochMs = json.getLong("dueAtEpochMs"),
            recurrenceIntervalMs = json.optLong("recurrenceIntervalMs", 0L),
            exactRequested = json.optBoolean("exactRequested", false),
        )
        val precision = reminderScheduler.schedule(reminder)
        return Result.ReminderCreated(reminder.id, precision)
    }

    private fun launch(intent: Intent) {
        require(intent.resolveActivity(app.packageManager) != null) { "No application can handle this action" }
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        app.startActivity(intent)
    }

    private fun normalizePhone(value: String): String? {
        if (value.length !in 3..32) return null
        val normalized = value.filter { it.isDigit() || it == '+' || it == '*' || it == '#' }
        return normalized.takeIf { it.length in 3..20 && (it.count { c -> c == '+' } <= 1) }
    }

    companion object {
        private val PACKAGE_NAME = Regex("^[A-Za-z0-9_]+(\\.[A-Za-z0-9_]+){1,8}$")
        private val EMAIL = Regex("^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$")
    }
}
