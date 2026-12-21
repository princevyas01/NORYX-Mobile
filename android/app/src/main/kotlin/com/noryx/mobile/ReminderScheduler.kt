package com.noryx.mobile

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import org.json.JSONException
import org.json.JSONObject
import java.util.LinkedHashMap

/**
 * Durable, app-private reminder ledger.
 *
 * AlarmManager registrations are volatile across device reboot, so this small
 * SharedPreferences ledger is the source used to reconstruct pending alarms.
 * Reminder payloads never enter logs. No exact-alarm permission is required:
 * NORYX intentionally uses setAndAllowWhileIdle(), not exact scheduling.
 */
object ReminderScheduler {
    const val ACTION_FIRE = "com.noryx.mobile.reminder.FIRE"
    private const val PREFS_NAME = "noryx_reminder_ledger_v1"
    private const val PENDING_KEY = "pending_json"
    private const val TERMINAL_KEY = "terminal_json"
    private const val BOOT_RECOVERY_KEY = "boot_recovery_pending"
    private const val BOOT_COUNT_KEY = "last_boot_count"
    private val lock = Any()

    data class ReminderRecord(
        val id: String,
        val title: String,
        val body: String,
        val fireAtMillis: Long,
    )

    data class TerminalRecord(val state: String, val changedAtMillis: Long)

    fun schedule(
        context: Context,
        id: String,
        title: String,
        body: String,
        fireAtMillis: Long,
    ) {
        val now = System.currentTimeMillis()
        ReminderRules.validate(id, title, body, fireAtMillis, now)
        synchronized(lock) {
            val pending = readPending(context)
            val terminal = readTerminal(context)
            // IDs are immutable once they reach a terminal state. This also
            // closes the race where SQLite still says scheduled while an alarm
            // fires concurrently with an app-screen reconciliation pass.
            if (terminal.containsKey(id)) return
            if (!pending.containsKey(id) && pending.size >= ReminderRules.MAX_PENDING) {
                throw IllegalStateException("NORYX already has ${ReminderRules.MAX_PENDING} pending reminders.")
            }
            val previous = pending[id]
            pending[id] = ReminderRecord(id, title, body, fireAtMillis)
            persist(context, pending, terminal)
            try {
                arm(context, pending.getValue(id))
            } catch (error: Exception) {
                if (previous == null) pending.remove(id) else pending[id] = previous
                persist(context, pending, terminal)
                throw error
            }
        }
    }

    fun cancel(context: Context, id: String) {
        if (!validId(id)) return
        synchronized(lock) {
            val pending = readPending(context)
            if (pending.remove(id) != null) {
                val terminal = readTerminal(context)
                addTerminal(terminal, id, TerminalRecord("cancelled", System.currentTimeMillis()))
                // Commit the terminal outcome before cancelling the volatile alarm.
                // A crash after commit leaves a harmless alarm whose receiver finds
                // no pending record; a failed commit leaves the original alarm intact.
                persist(context, pending, terminal)
            }
            cancelAlarm(context, id)
        }
    }

    /** Reconstruct every still-future AlarmManager registration after reboot or app resume. */
    fun reschedulePending(context: Context, afterBoot: Boolean = false): Int = synchronized(lock) {
        val prefs = preferences(context)
        val currentBootCount = readBootCount(context)
        val previousBootCount = prefs.getString(BOOT_COUNT_KEY, null)?.toIntOrNull()
        val bootCountChanged = currentBootCount >= 0 && previousBootCount != null &&
            currentBootCount != previousBootCount
        if (afterBoot || bootCountChanged) {
            check(prefs.edit().putString(BOOT_RECOVERY_KEY, "true").commit()) {
                "Could not persist pending NORYX boot recovery."
            }
        }
        // Keep the boot marker until missed-deadline reconciliation has committed.
        // The BOOT_COUNT fallback also catches boots where Android withheld the
        // BOOT_COMPLETED delivery while the package was force-stopped.
        val bootRecoveryPending = prefs.getString(BOOT_RECOVERY_KEY, "false") == "true" ||
            afterBoot || bootCountChanged
        val pending = readPending(context)
        val terminal = readTerminal(context)
        val now = System.currentTimeMillis()
        val elapsed = pending.values.filter { it.fireAtMillis <= now }
        if (bootRecoveryPending) {
            // The device was powered off when these deadlines passed. Do not
            // fire a burst of stale notifications after the owner unlocks it.
            elapsed.forEach { record ->
                addTerminal(terminal, record.id, TerminalRecord("missed", now))
                pending.remove(record.id)
            }
            if (elapsed.isNotEmpty()) persist(context, pending, terminal)
            val completed = prefs.edit().putString(BOOT_RECOVERY_KEY, "false")
            if (currentBootCount >= 0) completed.putString(BOOT_COUNT_KEY, currentBootCount.toString())
            check(completed.commit()) {
                "Could not finish NORYX boot recovery marker update."
            }
        }

        if (!bootRecoveryPending && currentBootCount >= 0 && previousBootCount == null) {
            check(prefs.edit().putString(BOOT_COUNT_KEY, currentBootCount.toString()).commit()) {
                "Could not initialize NORYX boot count marker."
            }
        }

        var armed = 0
        pending.values.forEach { record ->
            // A normal Activity resume must not classify an inexact/delayed alarm
            // as missed. Re-arm due entries immediately and let the receiver
            // consume the durable record exactly once.
            val adjusted = if (!afterBoot && record.fireAtMillis <= now) {
                record.copy(fireAtMillis = now + 1_000L)
            } else {
                record
            }
            arm(context, adjusted)
            armed++
        }
        armed
    }

    /** Read without consuming so a process death during notification delivery remains recoverable. */
    fun getPendingReminder(context: Context, id: String): ReminderRecord? {
        if (!validId(id)) return null
        return synchronized(lock) { readPending(context)[id] }
    }

    /** Mark fired only after NotificationManager.notify() returns successfully. */
    fun markFiredDelivered(context: Context, id: String): Boolean = finishDelivery(context, id, "fired")

    /** Persist an explicit terminal state when Android notifications are disabled. */
    fun markDeliveryBlocked(context: Context, id: String): Boolean = finishDelivery(context, id, "blocked")

    private fun finishDelivery(context: Context, id: String, state: String): Boolean {
        if (!validId(id)) return false
        synchronized(lock) {
            val pending = readPending(context)
            if (!pending.containsKey(id)) return false
            val terminal = readTerminal(context)
            addTerminal(terminal, id, TerminalRecord(state, System.currentTimeMillis()))
            pending.remove(id)
            // The durable state transition precedes volatile alarm cancellation.
            // If persistence fails, the pending record and its alarm remain retryable.
            persist(context, pending, terminal)
            cancelAlarm(context, id)
            return true
        }
    }

    fun terminalStates(context: Context): Map<String, String> = synchronized(lock) {
        readTerminal(context).mapValues { (_, value) -> value.state }
    }

    fun acknowledgeTerminalStates(context: Context, ids: List<String>) {
        synchronized(lock) {
            val terminal = readTerminal(context)
            ids.asSequence().filter(::validId).take(ReminderRules.MAX_TERMINAL).forEach(terminal::remove)
            writeTerminal(context, terminal)
        }
    }

    private fun arm(context: Context, record: ReminderRecord) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
            ?: throw IllegalStateException("Android AlarmManager is unavailable.")
        val operation = alarmPendingIntent(context, record.id, PendingIntent.FLAG_UPDATE_CURRENT)
            ?: throw IllegalStateException("Could not create the reminder alarm operation.")
        alarmManager.setAndAllowWhileIdle(
            AlarmManager.RTC_WAKEUP,
            record.fireAtMillis,
            operation,
        )
    }

    private fun cancelAlarm(context: Context, id: String) {
        val pendingIntent = alarmPendingIntent(context, id, PendingIntent.FLAG_NO_CREATE) ?: return
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
            ?: throw IllegalStateException("Android AlarmManager is unavailable.")
        alarmManager.cancel(pendingIntent)
        pendingIntent.cancel()
    }

    private fun alarmPendingIntent(context: Context, id: String, flag: Int): PendingIntent? {
        val intent = Intent(context, NoryxReminderReceiver::class.java)
            .setAction(ACTION_FIRE)
            .setData(Uri.parse("noryx-reminder://pending/$id"))
        val flags = flag or PendingIntent.FLAG_IMMUTABLE
        return PendingIntent.getBroadcast(context, 0, intent, flags)
    }

    private fun readBootCount(context: Context): Int = try {
        Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1)
    } catch (_: Exception) {
        -1
    }

    private fun validId(id: String): Boolean =
        id.length <= ReminderRules.MAX_ID_LENGTH && Regex("^[A-Za-z0-9_-]{8,96}$").matches(id)

    private fun addTerminal(
        terminal: LinkedHashMap<String, TerminalRecord>,
        id: String,
        record: TerminalRecord,
    ) {
        if (!terminal.containsKey(id)) {
            check(terminal.size < ReminderRules.MAX_TERMINAL) {
                "Native reminder outcome ledger is full; open NORYX to synchronize stored outcomes."
            }
        }
        terminal[id] = record
    }

    private fun preferences(context: Context) =
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    private fun readPending(context: Context): LinkedHashMap<String, ReminderRecord> {
        val raw = preferences(context).getString(PENDING_KEY, "{}") ?: "{}"
        val json = try {
            JSONObject(raw)
        } catch (error: JSONException) {
            throw IllegalStateException("NORYX reminder ledger is malformed; no entries were overwritten.", error)
        }
        val records = LinkedHashMap<String, ReminderRecord>()
        val keys = json.keys()
        while (keys.hasNext()) {
            val id = keys.next()
            val item = json.optJSONObject(id)
                ?: throw IllegalStateException("NORYX pending reminder record is malformed; no entries were overwritten.")
            val title = item.optString("title", "")
            val body = item.optString("body", "")
            val fireAt = item.optLong("fireAt", 0L)
            if (!validId(id) || title.isBlank() || title.length > ReminderRules.MAX_TITLE_LENGTH || body.length > ReminderRules.MAX_BODY_LENGTH || fireAt <= 0L) {
                throw IllegalStateException("NORYX pending reminder record violates its stored bounds; no entries were overwritten.")
            }
            if (records.size >= ReminderRules.MAX_PENDING) {
                throw IllegalStateException("NORYX pending reminder ledger exceeds its configured bound.")
            }
            records[id] = ReminderRecord(id, title, body, fireAt)
        }
        return records
    }

    private fun readTerminal(context: Context): LinkedHashMap<String, TerminalRecord> {
        val raw = preferences(context).getString(TERMINAL_KEY, "{}") ?: "{}"
        val json = try {
            JSONObject(raw)
        } catch (error: JSONException) {
            throw IllegalStateException("NORYX reminder state ledger is malformed; no entries were overwritten.", error)
        }
        val records = LinkedHashMap<String, TerminalRecord>()
        val keys = json.keys()
        while (keys.hasNext()) {
            val id = keys.next()
            val item = json.optJSONObject(id)
                ?: throw IllegalStateException("NORYX terminal reminder record is malformed; no outcomes were discarded.")
            val state = item.optString("state", "")
            val changedAt = item.optLong("changedAt", 0L)
            if (!validId(id) || state !in setOf("fired", "missed", "cancelled", "blocked") || changedAt <= 0L) {
                throw IllegalStateException("NORYX terminal reminder record violates its stored bounds; no outcomes were discarded.")
            }
            records[id] = TerminalRecord(state, changedAt)
            if (records.size > ReminderRules.MAX_TERMINAL) {
                throw IllegalStateException("NORYX reminder outcome ledger exceeds its configured bound.")
            }
        }
        return records
    }

    private fun persist(
        context: Context,
        pending: LinkedHashMap<String, ReminderRecord>,
        terminal: LinkedHashMap<String, TerminalRecord>,
    ) {
        val pendingJson = JSONObject()
        pending.values.forEach { record ->
            pendingJson.put(record.id, JSONObject()
                .put("title", record.title)
                .put("body", record.body)
                .put("fireAt", record.fireAtMillis))
        }
        val terminalJson = toJson(terminal)
        val committed = preferences(context).edit()
            .putString(PENDING_KEY, pendingJson.toString())
            .putString(TERMINAL_KEY, terminalJson.toString())
            .commit()
        check(committed) { "Could not persist the NORYX reminder ledger." }
    }

    private fun writeTerminal(context: Context, terminal: LinkedHashMap<String, TerminalRecord>) {
        check(terminal.size <= ReminderRules.MAX_TERMINAL) {
            "Native reminder outcome ledger exceeds its configured bound."
        }
        val committed = preferences(context).edit()
            .putString(TERMINAL_KEY, toJson(terminal).toString())
            .commit()
        check(committed) { "Could not acknowledge NORYX reminder states." }
    }

    private fun toJson(terminal: LinkedHashMap<String, TerminalRecord>): JSONObject {
        val json = JSONObject()
        terminal.forEach { (id, record) ->
            json.put(id, JSONObject().put("state", record.state).put("changedAt", record.changedAtMillis))
        }
        return json
    }
}
