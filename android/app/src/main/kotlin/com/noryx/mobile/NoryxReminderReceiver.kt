package com.noryx.mobile

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat

class NoryxReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ReminderScheduler.ACTION_FIRE) return
        val id = intent.data?.lastPathSegment ?: return
        val reminder = try {
            ReminderScheduler.getPendingReminder(context, id)
        } catch (_: Exception) {
            // A failed ledger transaction must not surface an untracked reminder.
            return
        } ?: return

        try {
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val channelId = "noryx_reminders"
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                manager.createNotificationChannel(
                    NotificationChannel(channelId, "NORYX reminders", NotificationManager.IMPORTANCE_DEFAULT),
                )
            }
            val channelEnabled = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                manager.getNotificationChannel(channelId)?.importance?.let {
                    it != NotificationManager.IMPORTANCE_NONE
                } ?: false
            } else {
                true
            }
            if (!manager.areNotificationsEnabled() || !channelEnabled) {
                // Do not label a notification as delivered when Android has disabled
                // notifications for the app or this channel. Keep this visible as a terminal state.
                ReminderScheduler.markDeliveryBlocked(context, reminder.id)
                return
            }
            val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
            val contentIntent = launch?.let {
                PendingIntent.getActivity(
                    context,
                    ReminderRules.stableNotificationId(reminder.id),
                    it,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
            }
            val notification = NotificationCompat.Builder(context, channelId)
                .setSmallIcon(R.drawable.ic_stat_noryx)
                .setContentTitle(reminder.title)
                .setContentText(reminder.body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(reminder.body))
                .setAutoCancel(true)
                .setContentIntent(contentIntent)
                .build()
            manager.notify(ReminderRules.stableNotificationId(reminder.id), notification)
            // Commit the terminal state after the notification is posted. If the process
            // dies before this point, MainActivity re-arms the still-pending record;
            // the stable notification ID replaces rather than duplicates the alert.
            ReminderScheduler.markFiredDelivered(context, reminder.id)
        } catch (_: Exception) {
            // Keep the durable pending record for retry. Android consumes this one-shot
            // alarm, but Activity resume / Reminders reconciliation re-arms it; an error
            // here must never crash the broadcast process or falsely mark it delivered.
        }
    }
}
