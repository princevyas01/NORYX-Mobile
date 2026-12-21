package com.noryx.mobile.database

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import com.noryx.mobile.documents.SafDocumentAccess
import com.noryx.mobile.reminders.ReminderScheduler
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.util.concurrent.Executors

/**
 * Flutter bridge for the detached local workspace module.
 *
 * Integration must reconcile this database with the authentic NORYX schema
 * before registering it. All SQLite operations run off the main thread.
 */
class NoryxLocalDataBridge : FlutterPlugin, ActivityAware,
    MethodChannel.MethodCallHandler, PluginRegistry.ActivityResultListener {

    private var appContext: Context? = null
    @Volatile private var activity: Activity? = null
    private var binding: ActivityPluginBinding? = null
    private var channel: MethodChannel? = null
    private var pendingPicker: MethodChannel.Result? = null
    private val worker = Executors.newSingleThreadExecutor { Thread(it, "NoryxLocalData").apply { isDaemon = true } }
    private val main = Handler(Looper.getMainLooper())
    private var database: LocalWorkspaceDatabase? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        database = LocalWorkspaceDatabase(binding.applicationContext)
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val context = appContext ?: return result.error("DETACHED", "Local data bridge detached", null)
        when (call.method) {
            "notes.create" -> execute(result) {
                val note = db().createNote(call.requiredString("title"), call.optionalString("body"))
                note.toMap()
            }
            "notes.update" -> execute(result) {
                val updated = db().updateNote(
                    call.requiredString("id"),
                    call.requiredString("title"),
                    call.optionalString("body"),
                    call.requiredLong("expectedRevision"),
                ) ?: error("Note changed or was deleted; reload before editing")
                updated.toMap()
            }
            "notes.delete" -> execute(result) {
                mapOf("deleted" to db().deleteNote(call.requiredString("id")))
            }
            "notes.list" -> execute(result) {
                db().listNotes(call.optionalInt("limit", 100)).map { it.toMap() }
            }
            "notes.search" -> execute(result) {
                db().searchNotes(call.requiredString("query"), call.optionalInt("limit", 50))
                    .map { it.toMap() }
            }
            "reminders.create" -> execute(result) {
                val row = db().createReminder(
                    title = call.requiredString("title"),
                    details = call.optionalString("details"),
                    dueAtEpochMs = call.requiredLong("dueAtEpochMs"),
                    recurrenceIntervalMs = call.optionalLong("recurrenceIntervalMs", 0L),
                    exactRequested = call.optionalBoolean("exactRequested", false),
                )
                val precision = ReminderScheduler(context, db()).schedule(row)
                row.toMap() + ("precision" to precision.name)
            }
            "reminders.update" -> execute(result) {
                val old = db().getReminder(call.requiredString("id"))
                    ?: error("Reminder not found")
                require(old.scheduleRevision == call.requiredLong("expectedRevision") && !old.completed) {
                    "Reminder changed or completed; reload before editing"
                }
                val scheduler = ReminderScheduler(context, db())
                scheduler.cancel(old.id, old.scheduleRevision)
                try {
                    val updated = db().updateReminder(
                        id = old.id,
                        title = call.requiredString("title"),
                        details = call.optionalString("details"),
                        dueAtEpochMs = call.requiredLong("dueAtEpochMs"),
                        recurrenceIntervalMs = call.optionalLong("recurrenceIntervalMs", 0L),
                        exactRequested = call.optionalBoolean("exactRequested", false),
                        expectedRevision = old.scheduleRevision,
                    ) ?: error("Reminder changed concurrently; reload before editing")
                    val precision = scheduler.schedule(updated)
                    updated.toMap() + ("precision" to precision.name)
                } catch (failure: Exception) {
                    // If the optimistic update failed, the old DB row is still current.
                    // If scheduling the new row failed after the DB update, do not
                    // silently re-arm the stale revision; surface the scheduler failure.
                    val current = runCatching { db().getReminder(old.id) }.getOrNull()
                    if (current?.scheduleRevision == old.scheduleRevision && !current.completed) {
                        runCatching { scheduler.schedule(old) }
                    }
                    throw failure
                }
            }
            "reminders.complete" -> execute(result) {
                val id = call.requiredString("id")
                val revision = call.requiredLong("expectedRevision")
                ReminderScheduler(context, db()).cancel(id, revision)
                mapOf("completed" to db().completeReminder(id, revision))
            }
            "reminders.delete" -> execute(result) {
                val id = call.requiredString("id")
                val revision = call.requiredLong("expectedRevision")
                ReminderScheduler(context, db()).cancel(id, revision)
                mapOf("deleted" to db().deleteReminder(id, revision))
            }
            "reminders.list" -> execute(result) {
                val scheduler = ReminderScheduler(context, db())
                db().pendingReminders().map {
                    it.toMap() + ("precision" to scheduler.currentPrecision(it).name)
                }
            }
            "documents.pick" -> beginDocumentPicker(result)
            "documents.list" -> execute(result) {
                db().documentGrants().map {
                    mapOf(
                        "uri" to it.uri,
                        "displayName" to it.displayName,
                        "mimeType" to it.mimeType,
                        "sizeBytes" to it.sizeBytes,
                        "persistedAtEpochMs" to it.persistedAtEpochMs,
                    )
                }
            }
            "documents.remove" -> execute(result) {
                val uri = Uri.parse(call.requiredString("uri"))
                mapOf("removed" to SafDocumentAccess(context, db()).remove(uri))
            }
            "documents.textPreview" -> execute(result) {
                val uri = Uri.parse(call.requiredString("uri"))
                require(db().documentGrants().any { it.uri == uri.toString() }) {
                    "Document must be selected through NORYX before reading"
                }
                mapOf("text" to com.noryx.mobile.documents.OfflineDocumentTextExtractor(context).extract(uri))
            }
            else -> result.notImplemented()
        }
    }

    private fun beginDocumentPicker(result: MethodChannel.Result) {
        val current = activity
        if (current == null || current.isFinishing || !current.hasWindowFocus()) {
            result.error("NOT_VISIBLE", "Open the document picker from a visible NORYX screen", null)
            return
        }
        if (pendingPicker != null) {
            result.error("PICKER_BUSY", "A document picker is already open", null)
            return
        }
        pendingPicker = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        try {
            current.startActivityForResult(intent, REQUEST_DOCUMENT)
        } catch (failure: Exception) {
            pendingPicker = null
            result.error("PICKER_FAILED", failure.message, null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_DOCUMENT) return false
        val result = pendingPicker ?: return true
        pendingPicker = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            result.success(null)
            return true
        }
        val context = appContext ?: run {
            result.error("DETACHED", "Local data bridge detached", null)
            return true
        }
        execute(result) {
            val selected = SafDocumentAccess(context, db()).persistSelection(data)
            mapOf(
                "uri" to selected.uri.toString(),
                "displayName" to selected.displayName,
                "mimeType" to selected.mimeType,
                "sizeBytes" to selected.sizeBytes,
            )
        }
        return true
    }

    private fun execute(result: MethodChannel.Result, block: () -> Any?) {
        worker.execute {
            try {
                val value = block()
                main.post { result.success(value) }
            } catch (failure: Throwable) {
                main.post {
                    result.error("LOCAL_DATA_ERROR", failure.message ?: failure.javaClass.simpleName, null)
                }
            }
        }
    }

    private fun db(): LocalWorkspaceDatabase =
        database ?: error("Local workspace database is not initialized")

    override fun onAttachedToActivity(binding: ActivityPluginBinding) = attach(binding)
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = attach(binding)
    override fun onDetachedFromActivityForConfigChanges() = detach()
    override fun onDetachedFromActivity() = detach()

    private fun attach(value: ActivityPluginBinding) {
        binding = value
        activity = value.activity
        value.addActivityResultListener(this)
    }

    private fun detach() {
        binding?.removeActivityResultListener(this)
        binding = null
        activity = null
        pendingPicker?.error("ACTIVITY_DETACHED", "Document picker was interrupted", null)
        pendingPicker = null
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        detach()
        channel?.setMethodCallHandler(null)
        channel = null
        worker.shutdown()
        val stopped = runCatching {
            worker.awaitTermination(5, java.util.concurrent.TimeUnit.SECONDS)
        }.getOrDefault(false)
        if (!stopped) {
            worker.shutdownNow()
            // Do not close SQLite while an interrupted worker may still be unwinding.
            Thread({
                runCatching {
                    while (!worker.awaitTermination(60, java.util.concurrent.TimeUnit.SECONDS)) {
                        worker.shutdownNow()
                    }
                }
                runCatching { database?.close() }
                database = null
            }, "NoryxLocalDataShutdown").apply { isDaemon = true }.start()
        } else {
            database?.close()
            database = null
        }
        appContext = null
    }

    private fun LocalWorkspaceDatabase.Note.toMap() = mapOf(
        "id" to id, "title" to title, "body" to body,
        "createdAt" to createdAt, "updatedAt" to updatedAt, "revision" to revision,
    )

    private fun LocalWorkspaceDatabase.Reminder.toMap() = mapOf(
        "id" to id, "title" to title, "details" to details,
        "dueAtEpochMs" to dueAtEpochMs,
        "recurrenceIntervalMs" to recurrenceIntervalMs,
        "exactRequested" to exactRequested,
        "completed" to completed,
        "scheduleRevision" to scheduleRevision,
        "createdAtEpochMs" to createdAtEpochMs,
    )

    private fun MethodCall.requiredString(name: String): String =
        argument<String>(name)?.takeIf { it.isNotBlank() } ?: error("$name is required")
    private fun MethodCall.optionalString(name: String): String = argument<String>(name).orEmpty()
    private fun MethodCall.requiredLong(name: String): Long =
        argument<Number>(name)?.toLong() ?: error("$name is required")
    private fun MethodCall.optionalLong(name: String, default: Long): Long =
        argument<Number>(name)?.toLong() ?: default
    private fun MethodCall.optionalInt(name: String, default: Int): Int =
        argument<Number>(name)?.toInt() ?: default
    private fun MethodCall.optionalBoolean(name: String, default: Boolean): Boolean =
        argument<Boolean>(name) ?: default

    companion object {
        const val CHANNEL = "com.noryx.mobile/local_data"
        private const val REQUEST_DOCUMENT = 8031
    }
}
