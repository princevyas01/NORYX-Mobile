package com.noryx.mobile.reminders

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.noryx.mobile.database.LocalWorkspaceDatabase

/** Reschedules local reminders after reboot or wall-clock/time-zone changes. */
class ReminderRescheduleReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        when (intent?.action) {
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED,
            "android.app.action.SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED" -> {
                val pending = goAsync()
                Thread({
                    val db = LocalWorkspaceDatabase(context.applicationContext)
                    try {
                        ReminderScheduler(context, db).rescheduleAll()
                    } finally {
                        runCatching { db.close() }
                        pending.finish()
                    }
                }, "NoryxReminderRestore").start()
            }
        }
    }
}
