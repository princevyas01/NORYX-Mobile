package com.noryx.mobile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Rebuilds only user-created reminder alarms after Android has finished booting. */
class NoryxReminderBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED) return
        try {
            ReminderScheduler.reschedulePending(context, afterBoot = true)
        } catch (_: Exception) {
            // Fail closed without launching the app or starting any foreground service.
            // A later user launch retries rescheduling from the same durable ledger.
        }
    }
}
