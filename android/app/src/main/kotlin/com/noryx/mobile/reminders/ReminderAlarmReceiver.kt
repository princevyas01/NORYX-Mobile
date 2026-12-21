package com.noryx.mobile.reminders

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.noryx.mobile.database.LocalWorkspaceDatabase

/**
 * Validates the alarm's reminder ID and schedule revision before showing
 * anything. Stale alarms created before an edit are silently ignored.
 */
class ReminderAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action != ACTION_FIRE) return
        val id = intent.getStringExtra(EXTRA_REMINDER_ID) ?: return
        val revision = intent.getLongExtra(EXTRA_REVISION, -1L)
        if (revision <= 0L) return

        val pendingResult = goAsync()
        Thread({
            val database = LocalWorkspaceDatabase(context.applicationContext)
            try {
                val app = context.applicationContext
                val reminder = database.getReminder(id) ?: return@Thread
                if (reminder.completed || reminder.scheduleRevision != revision) return@Thread
                val now = System.currentTimeMillis()
                if (reminder.dueAtEpochMs > now) {
                    ReminderScheduler(app, database).schedule(reminder)
                    return@Thread
                }

                postNotification(app, reminder.id, reminder.title, reminder.details)

                if (reminder.recurrenceIntervalMs > 0L) {
                    val next = database.advanceRecurringReminder(id, revision, now)
                    if (next != null) ReminderScheduler(app, database).schedule(next)
                } else {
                    database.completeReminder(id, revision)
                }
            } finally {
                runCatching { database.close() }
                pendingResult.finish()
            }
        }, "NoryxReminderAlarm").start()
    }

    private fun postNotification(
        context: Context,
        id: String,
        title: String,
        details: String,
    ) {
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return

        val manager = context.getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "NORYX reminders", NotificationManager.IMPORTANCE_DEFAULT)
            )
        }
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
        val contentIntent = launch?.let {
            android.app.PendingIntent.getActivity(
                context,
                id.hashCode(),
                it.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                android.app.PendingIntent.FLAG_UPDATE_CURRENT or android.app.PendingIntent.FLAG_IMMUTABLE,
            )
        }
        val notification = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_popup_reminder)
            .setContentTitle(title)
            .setContentText(details.ifBlank { "Reminder" })
            .setStyle(NotificationCompat.BigTextStyle().bigText(details.ifBlank { "Reminder" }))
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .apply { if (contentIntent != null) setContentIntent(contentIntent) }
            .build()
        manager.notify(id.hashCode(), notification)
    }

    companion object {
        const val ACTION_FIRE = "com.noryx.mobile.reminders.FIRE"
        const val EXTRA_REMINDER_ID = "reminder_id"
        const val EXTRA_REVISION = "schedule_revision"
        const val CHANNEL_ID = "noryx_reminders"
    }
}
