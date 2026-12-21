package com.noryx.mobile.database

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import java.util.UUID

/**
 * Standalone local workspace database reference for integration into the
 * authentic NORYX persistence layer. Do not ship alongside an existing app DB
 * without first reconciling schemas and migrations.
 */
class LocalWorkspaceDatabase(context: Context) :
    SQLiteOpenHelper(context.applicationContext, DATABASE_NAME, null, DATABASE_VERSION) {

    data class Note(
        val id: String,
        val title: String,
        val body: String,
        val createdAt: Long,
        val updatedAt: Long,
        val revision: Long,
    )

    data class Reminder(
        val id: String,
        val title: String,
        val details: String,
        val dueAtEpochMs: Long,
        val recurrenceIntervalMs: Long,
        val exactRequested: Boolean,
        val completed: Boolean,
        val scheduleRevision: Long,
        val createdAtEpochMs: Long,
    )

    data class DocumentGrant(
        val uri: String,
        val displayName: String,
        val mimeType: String,
        val sizeBytes: Long?,
        val persistedAtEpochMs: Long,
    )

    @Volatile private var ftsAvailable = false

    override fun onConfigure(db: SQLiteDatabase) {
        super.onConfigure(db)
        db.setForeignKeyConstraintsEnabled(true)
    }

    override fun onCreate(db: SQLiteDatabase) {
        createSchema(db)
    }

    override fun onOpen(db: SQLiteDatabase) {
        super.onOpen(db)
        ftsAvailable = db.rawQuery(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='notes_fts' LIMIT 1",
            null
        ).use { it.moveToFirst() }
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        // This detached DB only supports additive, explicit migrations.
        // Never destructively recreate user data on an unknown version.
        if (oldVersion < 1) createSchema(db)
    }

    private fun createSchema(db: SQLiteDatabase) {
        db.execSQL("""
            CREATE TABLE notes(
              id TEXT PRIMARY KEY NOT NULL,
              title TEXT NOT NULL,
              body TEXT NOT NULL,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL,
              revision INTEGER NOT NULL DEFAULT 1 CHECK(revision > 0)
            )
        """.trimIndent())
        db.execSQL("CREATE INDEX notes_updated_at_idx ON notes(updated_at DESC)")
        db.execSQL("""
            CREATE TABLE reminders(
              id TEXT PRIMARY KEY NOT NULL,
              title TEXT NOT NULL,
              details TEXT NOT NULL DEFAULT '',
              due_at INTEGER NOT NULL,
              recurrence_interval_ms INTEGER NOT NULL DEFAULT 0 CHECK(recurrence_interval_ms >= 0),
              exact_requested INTEGER NOT NULL DEFAULT 0 CHECK(exact_requested IN (0,1)),
              completed INTEGER NOT NULL DEFAULT 0 CHECK(completed IN (0,1)),
              schedule_revision INTEGER NOT NULL DEFAULT 1 CHECK(schedule_revision > 0),
              created_at INTEGER NOT NULL
            )
        """.trimIndent())
        db.execSQL("CREATE INDEX reminders_due_idx ON reminders(completed, due_at)")
        db.execSQL("""
            CREATE TABLE document_grants(
              uri TEXT PRIMARY KEY NOT NULL,
              display_name TEXT NOT NULL,
              mime_type TEXT NOT NULL,
              size_bytes INTEGER,
              persisted_at INTEGER NOT NULL
            )
        """.trimIndent())
        try {
            db.execSQL("""
                CREATE VIRTUAL TABLE notes_fts USING fts5(
                  note_id UNINDEXED, title, body, tokenize='unicode61'
                )
            """.trimIndent())
            db.execSQL("""
                CREATE TRIGGER notes_fts_insert AFTER INSERT ON notes BEGIN
                  INSERT INTO notes_fts(note_id,title,body) VALUES(new.id,new.title,new.body);
                END
            """.trimIndent())
            db.execSQL("""
                CREATE TRIGGER notes_fts_update AFTER UPDATE ON notes BEGIN
                  DELETE FROM notes_fts WHERE note_id=old.id;
                  INSERT INTO notes_fts(note_id,title,body) VALUES(new.id,new.title,new.body);
                END
            """.trimIndent())
            db.execSQL("""
                CREATE TRIGGER notes_fts_delete AFTER DELETE ON notes BEGIN
                  DELETE FROM notes_fts WHERE note_id=old.id;
                END
            """.trimIndent())
            ftsAvailable = true
        } catch (_: Exception) {
            // FTS5 is optional. Search falls back to parameterized LIKE.
            ftsAvailable = false
        }
    }

    @Synchronized
    fun createNote(title: String, body: String, now: Long = System.currentTimeMillis()): Note {
        validateText(title, 200, "title")
        validateText(body, 200_000, "body", allowEmpty = true)
        val id = UUID.randomUUID().toString()
        val values = ContentValues().apply {
            put("id", id); put("title", title.trim()); put("body", body)
            put("created_at", now); put("updated_at", now); put("revision", 1L)
        }
        check(writableDatabase.insertOrThrow("notes", null, values) != -1L)
        return getNote(id) ?: error("New note could not be read back")
    }

    @Synchronized
    fun updateNote(id: String, title: String, body: String, expectedRevision: Long, now: Long = System.currentTimeMillis()): Note? {
        validateId(id)
        validateText(title, 200, "title")
        validateText(body, 200_000, "body", allowEmpty = true)
        val values = ContentValues().apply {
            put("title", title.trim()); put("body", body); put("updated_at", now)
            put("revision", expectedRevision + 1)
        }
        val changed = writableDatabase.update(
            "notes", values, "id=? AND revision=?",
            arrayOf(id, expectedRevision.toString())
        )
        return if (changed == 1) getNote(id) else null
    }

    @Synchronized
    fun deleteNote(id: String): Boolean {
        validateId(id)
        return writableDatabase.delete("notes", "id=?", arrayOf(id)) == 1
    }

    @Synchronized
    fun getNote(id: String): Note? {
        validateId(id)
        return readableDatabase.query(
            "notes", NOTE_COLUMNS, "id=?", arrayOf(id), null, null, null, "1"
        ).use { cursor -> if (cursor.moveToFirst()) cursor.toNote() else null }
    }

    @Synchronized
    fun listNotes(limit: Int = 100): List<Note> {
        require(limit in 1..500)
        return readableDatabase.query(
            "notes", NOTE_COLUMNS, null, null, null, null,
            "updated_at DESC", limit.toString()
        ).use { it.mapNotes() }
    }

    @Synchronized
    fun searchNotes(query: String, limit: Int = 50): List<Note> {
        require(query.length in 1..200)
        require(limit in 1..200)
        val db = readableDatabase
        val results = if (ftsAvailable && query.none { it in "\"*:" }) {
            runCatching {
                db.rawQuery(
                    """
                    SELECT n.id,n.title,n.body,n.created_at,n.updated_at,n.revision
                    FROM notes n JOIN notes_fts f ON f.note_id=n.id
                    WHERE notes_fts MATCH ?
                    ORDER BY n.updated_at DESC LIMIT ?
                    """.trimIndent(),
                    arrayOf(query.trim(), limit.toString())
                ).use { it.mapNotes() }
            }.getOrElse { fallbackSearch(query, limit) }
        } else fallbackSearch(query, limit)
        return results
    }

    private fun fallbackSearch(query: String, limit: Int): List<Note> {
        val escaped = query.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
        val pattern = "%$escaped%"
        return readableDatabase.query(
            "notes", NOTE_COLUMNS, "title LIKE ? ESCAPE '\\' OR body LIKE ? ESCAPE '\\'",
            arrayOf(pattern, pattern), null, null, "updated_at DESC", limit.toString()
        ).use { it.mapNotes() }
    }

    @Synchronized
    fun createReminder(
        title: String,
        details: String,
        dueAtEpochMs: Long,
        recurrenceIntervalMs: Long = 0L,
        exactRequested: Boolean = false,
        now: Long = System.currentTimeMillis(),
    ): Reminder {
        validateText(title, 200, "title")
        validateText(details, 4_000, "details", allowEmpty = true)
        require(dueAtEpochMs > now - 60_000L) { "Reminder time is already in the past" }
        require(recurrenceIntervalMs == 0L || recurrenceIntervalMs >= MIN_RECURRENCE_MS)
        val id = UUID.randomUUID().toString()
        val values = ContentValues().apply {
            put("id", id); put("title", title.trim()); put("details", details)
            put("due_at", dueAtEpochMs); put("recurrence_interval_ms", recurrenceIntervalMs)
            put("exact_requested", if (exactRequested) 1 else 0); put("completed", 0)
            put("schedule_revision", 1L); put("created_at", now)
        }
        writableDatabase.insertOrThrow("reminders", null, values)
        return getReminder(id) ?: error("Reminder could not be read back")
    }

    @Synchronized
    fun getReminder(id: String): Reminder? {
        validateId(id)
        return readableDatabase.query(
            "reminders", REMINDER_COLUMNS, "id=?", arrayOf(id), null, null, null, "1"
        ).use { cursor -> if (cursor.moveToFirst()) cursor.toReminder() else null }
    }

    @Synchronized
    fun pendingReminders(): List<Reminder> =
        readableDatabase.query(
            "reminders", REMINDER_COLUMNS, "completed=0", null, null, null, "due_at ASC"
        ).use { it.mapReminders() }

    @Synchronized
    fun updateReminder(
        id: String,
        title: String,
        details: String,
        dueAtEpochMs: Long,
        recurrenceIntervalMs: Long,
        exactRequested: Boolean,
        expectedRevision: Long,
        now: Long = System.currentTimeMillis(),
    ): Reminder? {
        validateId(id)
        validateText(title, 200, "title")
        validateText(details, 4_000, "details", allowEmpty = true)
        require(dueAtEpochMs > now - 60_000L) { "Reminder time is already in the past" }
        require(recurrenceIntervalMs == 0L || recurrenceIntervalMs >= MIN_RECURRENCE_MS)
        require(expectedRevision > 0L)
        val values = ContentValues().apply {
            put("title", title.trim())
            put("details", details)
            put("due_at", dueAtEpochMs)
            put("recurrence_interval_ms", recurrenceIntervalMs)
            put("exact_requested", if (exactRequested) 1 else 0)
            put("schedule_revision", expectedRevision + 1L)
        }
        val changed = writableDatabase.update(
            "reminders", values,
            "id=? AND completed=0 AND schedule_revision=?",
            arrayOf(id, expectedRevision.toString())
        )
        return if (changed == 1) getReminder(id) else null
    }

    @Synchronized
    fun deleteReminder(id: String, expectedRevision: Long): Boolean {
        validateId(id)
        require(expectedRevision > 0L)
        return writableDatabase.delete(
            "reminders", "id=? AND schedule_revision=?",
            arrayOf(id, expectedRevision.toString())
        ) == 1
    }

    @Synchronized
    fun completeReminder(id: String, expectedRevision: Long): Boolean {
        validateId(id)
        val values = ContentValues().apply {
            put("completed", 1); put("schedule_revision", expectedRevision + 1)
        }
        return writableDatabase.update(
            "reminders", values, "id=? AND completed=0 AND schedule_revision=?",
            arrayOf(id, expectedRevision.toString())
        ) == 1
    }

    /** Called only by the receiver after matching id + revision with a due row. */
    @Synchronized
    fun advanceRecurringReminder(id: String, expectedRevision: Long, now: Long): Reminder? {
        validateId(id)
        val item = getReminder(id) ?: return null
        if (item.completed || item.scheduleRevision != expectedRevision || item.recurrenceIntervalMs <= 0L) return null
        var next = item.dueAtEpochMs
        do {
            next = Math.addExact(next, item.recurrenceIntervalMs)
        } while (next <= now)
        val values = ContentValues().apply {
            put("due_at", next); put("schedule_revision", expectedRevision + 1)
        }
        val count = writableDatabase.update(
            "reminders", values,
            "id=? AND completed=0 AND schedule_revision=?",
            arrayOf(id, expectedRevision.toString())
        )
        return if (count == 1) getReminder(id) else null
    }

    @Synchronized
    fun saveDocumentGrant(grant: DocumentGrant) {
        require(grant.uri.startsWith("content://"))
        validateText(grant.displayName, 500, "displayName")
        validateText(grant.mimeType, 200, "mimeType")
        require(grant.sizeBytes == null || grant.sizeBytes >= 0)
        val values = ContentValues().apply {
            put("uri", grant.uri); put("display_name", grant.displayName)
            put("mime_type", grant.mimeType); grant.sizeBytes?.let { put("size_bytes", it) }
            put("persisted_at", grant.persistedAtEpochMs)
        }
        writableDatabase.insertWithOnConflict("document_grants", null, values, SQLiteDatabase.CONFLICT_REPLACE)
    }

    @Synchronized
    fun documentGrants(): List<DocumentGrant> =
        readableDatabase.query(
            "document_grants",
            arrayOf("uri", "display_name", "mime_type", "size_bytes", "persisted_at"),
            null, null, null, null, "persisted_at DESC"
        ).use { cursor ->
            buildList {
                while (cursor.moveToNext()) {
                    add(
                        DocumentGrant(
                            uri = cursor.getString(0),
                            displayName = cursor.getString(1),
                            mimeType = cursor.getString(2),
                            sizeBytes = if (cursor.isNull(3)) null else cursor.getLong(3),
                            persistedAtEpochMs = cursor.getLong(4),
                        )
                    )
                }
            }
        }

    @Synchronized
    fun deleteDocumentGrant(uri: String): Boolean {
        require(uri.startsWith("content://"))
        return writableDatabase.delete("document_grants", "uri=?", arrayOf(uri)) == 1
    }

    private fun validateText(value: String, max: Int, label: String, allowEmpty: Boolean = false) {
        require(value.length <= max && (allowEmpty || value.isNotBlank())) { "Invalid $label" }
    }

    private fun validateId(id: String) {
        require(runCatching { UUID.fromString(id) }.isSuccess) { "Invalid local record ID" }
    }

    private fun android.database.Cursor.mapNotes(): List<Note> = use { cursor ->
        buildList { while (cursor.moveToNext()) add(cursor.toNote()) }
    }

    private fun android.database.Cursor.toNote() = Note(
        getString(0), getString(1), getString(2), getLong(3), getLong(4), getLong(5)
    )

    private fun android.database.Cursor.mapReminders(): List<Reminder> = use { cursor ->
        buildList { while (cursor.moveToNext()) add(cursor.toReminder()) }
    }

    private fun android.database.Cursor.toReminder() = Reminder(
        id = getString(0),
        title = getString(1),
        details = getString(2),
        dueAtEpochMs = getLong(3),
        recurrenceIntervalMs = getLong(4),
        exactRequested = getInt(5) != 0,
        completed = getInt(6) != 0,
        scheduleRevision = getLong(7),
        createdAtEpochMs = getLong(8),
    )

    companion object {
        const val DATABASE_NAME = "noryx_local_workspace.db"
        const val DATABASE_VERSION = 1
        const val MIN_RECURRENCE_MS = 15 * 60 * 1000L
        private val NOTE_COLUMNS = arrayOf("id", "title", "body", "created_at", "updated_at", "revision")
        private val REMINDER_COLUMNS = arrayOf("id", "title", "details", "due_at", "recurrence_interval_ms", "exact_requested", "completed", "schedule_revision", "created_at")
    }
}
