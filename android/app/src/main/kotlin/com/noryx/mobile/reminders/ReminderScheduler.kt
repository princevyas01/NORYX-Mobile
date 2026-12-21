package com.noryx.mobile.reminders

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import com.noryx.mobile.database.LocalWorkspaceDatabase

/**
 * Reminder scheduling adapter. Exact alarms are used only where requested and
 * permitted by Android's special-access setting; otherwise a best-effort idle
 * alarm is used and the UI must disclose reduced timing precision.
 */
class ReminderScheduler(
    context: Context,
    private val database: LocalWorkspaceDatabase,
) {
    enum class Precision { EXACT, INEXACT_FALLBACK }

    private val app = context.applicationContext
    private val alarmManager = app.getSystemService(AlarmManager::class.java)

    fun currentPrecision(reminder: LocalWorkspaceDatabase.Reminder): Precision {
        val exactAllowed = Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
            runCatching { alarmManager.canScheduleExactAlarms() }.getOrDefault(false)
        return if (reminder.exactRequested && exactAllowed) Precision.EXACT
        else Precision.INEXACT_FALLBACK
    }

    fun schedule(reminder: LocalWorkspaceDatabase.Reminder): Precision {
        require(!reminder.completed)
        val pending = pendingIntent(reminder.id, reminder.scheduleRevision)
        val exactAllowed = Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
            runCatching { alarmManager.canScheduleExactAlarms() }.getOrDefault(false)

        if (reminder.exactRequested && exactAllowed) {
            alarmManager.setExactAndAllowWhileIdle(
                AlarmManager.RTC_WAKEUP,
                reminder.dueAtEpochMs,
                pending,
            )
            return Precision.EXACT
        }

        alarmManager.setAndAllowWhileIdle(
            AlarmManager.RTC_WAKEUP,
            reminder.dueAtEpochMs,
            pending,
        )
        return Precision.INEXACT_FALLBACK
    }

    fun cancel(reminderId: String, scheduleRevision: Long = 0L) {
        val pending = pendingIntent(reminderId, scheduleRevision)
        alarmManager.cancel(pending)
        pending.cancel()
    }

    /** Call only from a visible settings screen after user taps "Improve timing". */
    fun exactAlarmSettingsIntent(): Intent? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        if (runCatching { alarmManager.canScheduleExactAlarms() }.getOrDefault(false)) return null
        return Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM).apply {
            data = android.net.Uri.parse("package:${app.packageName}")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
    }

    fun rescheduleAll() {
        database.pendingReminders().forEach { reminder ->
            runCatching { schedule(reminder) }
        }
    }

    private fun pendingIntent(id: String, revision: Long): PendingIntent {
        val requestCode = id.hashCode()
        val intent = Intent(app, ReminderAlarmReceiver::class.java).apply {
            action = ReminderAlarmReceiver.ACTION_FIRE
            data = android.net.Uri.parse("noryx-reminder://$id/$revision")
            putExtra(ReminderAlarmReceiver.EXTRA_REMINDER_ID, id)
            putExtra(ReminderAlarmReceiver.EXTRA_REVISION, revision)
        }
        return PendingIntent.getBroadcast(
            app,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}
