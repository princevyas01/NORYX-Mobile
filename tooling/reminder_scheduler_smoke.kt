package com.noryx.mobile

import android.app.AlarmManager
import android.app.NotificationManager
import android.app.NotificationChannel
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.net.Uri
import org.json.JSONObject

private class ReminderTestContext : Context() {
    val alarms: AlarmManager
        get() = getSystemService(Context.ALARM_SERVICE) as AlarmManager
    val preferences: SharedPreferences
        get() = getSharedPreferences("noryx_reminder_ledger_v1", Context.MODE_PRIVATE)
}

private fun writePending(context: ReminderTestContext, id: String, fireAt: Long) {
    val rows = JSONObject(context.preferences.getString("pending_json", "{}") ?: "{}")
        .put(
            id,
            JSONObject()
                .put("title", "Recovered")
                .put("body", "Reminder body")
                .put("fireAt", fireAt),
        )
    check(context.preferences.edit().putString("pending_json", rows.toString()).commit())
}

fun main() {
    val context = ReminderTestContext()
    val now = System.currentTimeMillis()
    val id = "reminder_12345"

    // Corrupt ledger records fail closed without being silently dropped.
    val corruptPendingContext = ReminderTestContext()
    val corruptPendingRaw = JSONObject().put("invalid id", JSONObject()
        .put("title", "Keep me")
        .put("body", "Never silently discard")
        .put("fireAt", System.currentTimeMillis() + 60_000L)).toString()
    check(corruptPendingContext.preferences.edit().putString("pending_json", corruptPendingRaw).commit())
    var corruptPendingBlocked = false
    try {
        ReminderScheduler.getPendingReminder(corruptPendingContext, "reminder_missing_1")
    } catch (_: IllegalStateException) {
        corruptPendingBlocked = true
    }
    check(corruptPendingBlocked)
    check(corruptPendingContext.preferences.getString("pending_json", "") == corruptPendingRaw)

    val corruptTerminalContext = ReminderTestContext()
    val corruptTerminalRaw = JSONObject().put("reminder_corrupt_1", JSONObject()
        .put("state", "unknown")
        .put("changedAt", System.currentTimeMillis())).toString()
    check(corruptTerminalContext.preferences.edit().putString("terminal_json", corruptTerminalRaw).commit())
    var corruptTerminalBlocked = false
    try {
        ReminderScheduler.terminalStates(corruptTerminalContext)
    } catch (_: IllegalStateException) {
        corruptTerminalBlocked = true
    }
    check(corruptTerminalBlocked)
    check(corruptTerminalContext.preferences.getString("terminal_json", "") == corruptTerminalRaw)

    // BOOT_COUNT detects a reboot even when a force-stopped package did not
    // receive BOOT_COMPLETED before the user reopened NORYX.
    val bootCountContext = ReminderTestContext()
    bootCountContext.contentResolver.bootCount = 42
    ReminderScheduler.reschedulePending(bootCountContext, afterBoot = false)
    val rebootedId = "reminder_boot_count_1"
    writePending(bootCountContext, rebootedId, System.currentTimeMillis() - 60_000L)
    bootCountContext.contentResolver.bootCount = 43
    ReminderScheduler.reschedulePending(bootCountContext, afterBoot = false)
    check(ReminderScheduler.getPendingReminder(bootCountContext, rebootedId) == null)
    check(ReminderScheduler.terminalStates(bootCountContext)[rebootedId] == "missed")
    check(bootCountContext.preferences.getString("boot_recovery_pending", "false") == "false")
    check(bootCountContext.preferences.getString("last_boot_count", "") == "43")

    // Native scheduling writes its durable ledger and registers an alarm.
    ReminderScheduler.schedule(context, id, "Study", "Read chapter 4", now + 60_000L)
    check(ReminderScheduler.getPendingReminder(context, id)?.title == "Study")
    check(context.alarms.scheduled.size == 1)

    // Updating a reminder ID is idempotent and does not create a second alarm.
    ReminderScheduler.schedule(context, id, "Study updated", "Read chapter 5", now + 90_000L)
    check(context.alarms.scheduled.size == 1)
    check(ReminderScheduler.getPendingReminder(context, id)?.body == "Read chapter 5")

    // A notification delivery is terminal only after the caller confirms notify().
    check(ReminderScheduler.getPendingReminder(context, id) != null)
    check(ReminderScheduler.markFiredDelivered(context, id))
    check(ReminderScheduler.getPendingReminder(context, id) == null)
    check(ReminderScheduler.terminalStates(context)[id] == "fired")
    check(!ReminderScheduler.markFiredDelivered(context, id))

    // Cancelling removes the alarm and moves the record into the terminal ledger.
    val cancelId = "reminder_cancel_1"
    ReminderScheduler.schedule(context, cancelId, "Cancel me", "", System.currentTimeMillis() + 60_000L)
    check(context.alarms.scheduled.size == 1)
    ReminderScheduler.cancel(context, cancelId)
    check(context.alarms.scheduled.isEmpty())
    check(ReminderScheduler.terminalStates(context)[cancelId] == "cancelled")

    // A normal app resume re-arms an overdue record; it does not call it missed.
    val resumeId = "reminder_resume_1"
    writePending(context, resumeId, System.currentTimeMillis() - 60_000L)
    val beforeResume = System.currentTimeMillis()
    check(ReminderScheduler.reschedulePending(context, afterBoot = false) == 1)
    val resumed = ReminderScheduler.getPendingReminder(context, resumeId)
    check(resumed != null)
    check(resumed!!.fireAtMillis < beforeResume) // Original ledger deadline is preserved.
    check(context.alarms.scheduled.values.single().triggerAtMillis > beforeResume)
    check(ReminderScheduler.terminalStates(context)[resumeId] == null)

    // A reboot marks deadlines that elapsed while powered off as missed.
    val bootId = "reminder_boot_001"
    writePending(context, bootId, System.currentTimeMillis() - 60_000L)
    context.alarms.scheduled.clear()
    val bootReceiver = NoryxReminderBootReceiver()
    bootReceiver.onReceive(context, Intent().setAction("com.example.UNRELATED"))
    check(ReminderScheduler.getPendingReminder(context, bootId) != null)
    bootReceiver.onReceive(context, Intent().setAction(Intent.ACTION_BOOT_COMPLETED))
    check(ReminderScheduler.getPendingReminder(context, bootId) == null)
    check(ReminderScheduler.terminalStates(context)[bootId] == "missed")

    // Terminal acknowledgements are bounded and remove only requested records.
    ReminderScheduler.acknowledgeTerminalStates(context, listOf(bootId))
    check(ReminderScheduler.terminalStates(context)[bootId] == null)

    // Exercise the actual BroadcastReceiver with notifications disabled.
    val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    val receiver = NoryxReminderReceiver()
    val blockedId = "reminder_blocked_1"
    manager.notificationsEnabled = false
    ReminderScheduler.schedule(context, blockedId, "Permission test", "", System.currentTimeMillis() + 60_000L)
    receiver.onReceive(
        context,
        Intent().setAction(ReminderScheduler.ACTION_FIRE)
            .setData(Uri.parse("noryx-reminder://pending/$blockedId")),
    )
    check(ReminderScheduler.getPendingReminder(context, blockedId) == null)
    check(ReminderScheduler.terminalStates(context)[blockedId] == "blocked")

    // With notifications enabled, the receiver posts and only then marks fired.
    manager.notificationsEnabled = true
    val deliveredId = "reminder_delivered_1"
    ReminderScheduler.schedule(context, deliveredId, "Delivered", "Notification body", System.currentTimeMillis() + 60_000L)
    receiver.onReceive(
        context,
        Intent().setAction(ReminderScheduler.ACTION_FIRE)
            .setData(Uri.parse("noryx-reminder://pending/$deliveredId")),
    )
    check(manager.posted.containsKey(ReminderRules.stableNotificationId(deliveredId)))
    check(ReminderScheduler.terminalStates(context)[deliveredId] == "fired")
    check(ReminderScheduler.getPendingReminder(context, deliveredId) == null)

    // A user-blocked notification channel is not reported as a successful delivery.
    val channelBlockedId = "reminder_channel_blocked_1"
    manager.getNotificationChannel("noryx_reminders")!!.importance = NotificationManager.IMPORTANCE_NONE
    ReminderScheduler.schedule(context, channelBlockedId, "Channel test", "", System.currentTimeMillis() + 60_000L)
    receiver.onReceive(
        context,
        Intent().setAction(ReminderScheduler.ACTION_FIRE)
            .setData(Uri.parse("noryx-reminder://pending/$channelBlockedId")),
    )
    check(ReminderScheduler.terminalStates(context)[channelBlockedId] == "blocked")

    // Terminal outcomes are never silently evicted. A full ledger blocks the
    // new terminal transition while preserving the pending record for retry.
    val terminalIds = (0 until ReminderRules.MAX_TERMINAL).map { "old_terminal_$it" }
    val fullTerminalLedger = JSONObject()
    terminalIds.forEach { terminalId ->
        fullTerminalLedger.put(
            terminalId,
            JSONObject().put("state", "fired").put("changedAt", System.currentTimeMillis()),
        )
    }
    check(context.preferences.edit().putString("terminal_json", fullTerminalLedger.toString()).commit())
    val capacityId = "reminder_capacity_1"
    ReminderScheduler.schedule(context, capacityId, "Capacity", "Retry after sync", System.currentTimeMillis() + 60_000L)
    var capacityBlocked = false
    try {
        ReminderScheduler.markFiredDelivered(context, capacityId)
    } catch (_: IllegalStateException) {
        capacityBlocked = true
    }
    check(capacityBlocked)
    check(ReminderScheduler.getPendingReminder(context, capacityId) != null)
    check(context.alarms.scheduled.values.any { it.operation.intent.data?.lastPathSegment == capacityId })

    // A failed cancellation commit must not remove the alarm before its terminal
    // outcome can be stored. Retrying after reconciliation is safe.
    val cancelCapacityId = "reminder_cancel_capacity_1"
    ReminderScheduler.schedule(context, cancelCapacityId, "Cancel capacity", "Retry after sync", System.currentTimeMillis() + 60_000L)
    var cancelBlocked = false
    try {
        ReminderScheduler.cancel(context, cancelCapacityId)
    } catch (_: IllegalStateException) {
        cancelBlocked = true
    }
    check(cancelBlocked)
    check(ReminderScheduler.getPendingReminder(context, cancelCapacityId) != null)
    check(context.alarms.scheduled.values.any { it.operation.intent.data?.lastPathSegment == cancelCapacityId })

    // The boot receiver can fail to classify missed reminders when its outcome
    // ledger is full. Persist the boot marker and retry after the app syncs old
    // terminal rows into SQLite and acknowledges them.
    val deferredBootId = "reminder_boot_deferred_1"
    writePending(context, deferredBootId, System.currentTimeMillis() - 60_000L)
    var bootRecoveryBlocked = false
    try {
        ReminderScheduler.reschedulePending(context, afterBoot = true)
    } catch (_: IllegalStateException) {
        bootRecoveryBlocked = true
    }
    check(bootRecoveryBlocked)
    check(context.preferences.getString("boot_recovery_pending", "false") == "true")
    check(ReminderScheduler.getPendingReminder(context, deferredBootId) != null)

    ReminderScheduler.acknowledgeTerminalStates(context, terminalIds.take(3))
    check(ReminderScheduler.markFiredDelivered(context, capacityId))
    check(ReminderScheduler.terminalStates(context)[capacityId] == "fired")
    ReminderScheduler.cancel(context, cancelCapacityId)
    check(ReminderScheduler.terminalStates(context)[cancelCapacityId] == "cancelled")
    check(ReminderScheduler.reschedulePending(context, afterBoot = false) >= 0)
    check(ReminderScheduler.getPendingReminder(context, deferredBootId) == null)
    check(ReminderScheduler.terminalStates(context)[deferredBootId] == "missed")
    check(context.preferences.getString("boot_recovery_pending", "false") == "false")

    // Once terminal, a stale SQLite scheduled row cannot reactivate this ID.
    ReminderScheduler.schedule(context, capacityId, "Stale row", "Must not revive", System.currentTimeMillis() + 90_000L)
    check(ReminderScheduler.getPendingReminder(context, capacityId) == null)

    println("PASS: 52 native reminder scheduler and receiver lifecycle assertions.")
}
