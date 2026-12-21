package android.app
import android.content.Context
import android.content.Intent
import android.os.IBinder
import java.util.concurrent.ConcurrentHashMap
open class Notification
class NotificationChannel(val id: String, val name: CharSequence, var importance: Int) {
    var description: String = ""
    fun setShowBadge(v: Boolean) {}
}
class NotificationManager {
    val posted = ConcurrentHashMap<Int, Notification>()
    private val channels = ConcurrentHashMap<String, NotificationChannel>()
    var notificationsEnabled: Boolean = true
    fun areNotificationsEnabled(): Boolean = notificationsEnabled
    fun createNotificationChannel(channel: NotificationChannel) { channels.putIfAbsent(channel.id, channel) }
    fun getNotificationChannel(id: String): NotificationChannel? = channels[id]
    fun notify(id: Int, n: Notification) { if (notificationsEnabled) posted[id] = n }
    companion object { const val IMPORTANCE_NONE = 0; const val IMPORTANCE_LOW = 2; const val IMPORTANCE_DEFAULT = 3 }
}
class AlarmManager {
    data class Alarm(val triggerAtMillis: Long, val operation: PendingIntent)
    val scheduled = ConcurrentHashMap<String, Alarm>()
    fun setAndAllowWhileIdle(type: Int, at: Long, operation: PendingIntent) {
        scheduled[operation.identity] = Alarm(at, operation)
    }
    fun cancel(operation: PendingIntent) { scheduled.remove(operation.identity) }
    companion object { const val RTC_WAKEUP = 0 }
}
class PendingIntent private constructor(val identity: String, var intent: Intent) {
    companion object {
        const val FLAG_UPDATE_CURRENT = 1
        const val FLAG_IMMUTABLE = 2
        const val FLAG_NO_CREATE = 4
        private val registry = ConcurrentHashMap<String, PendingIntent>()

        fun getBroadcast(c: Context, request: Int, i: Intent, flags: Int): PendingIntent? {
            val key = "broadcast:${i.action}:${i.data}"
            val existing = registry[key]
            if (flags and FLAG_NO_CREATE != 0) return existing
            if (existing != null) { existing.intent = i; return existing }
            return PendingIntent(key, i).also { registry[key] = it }
        }
        fun getService(c: Context, request: Int, i: Intent, flags: Int): PendingIntent =
            PendingIntent("service:${i.action}:${i.data}:${request}", i)
        fun getActivity(c: Context, request: Int, i: Intent, flags: Int): PendingIntent =
            PendingIntent("activity:${i.action}:${i.data}:${request}", i)
    }
    fun cancel() { registry.remove(identity) }
}
open class Service : Context() {
    open fun onBind(intent: Intent?): IBinder? = null
    open fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = 0
    open fun onDestroy() {}
    fun stopSelf() {}
    fun stopSelf(id: Int) {}
    fun stopForeground(flags: Int) {}
    fun startForeground(id: Int, n: Notification) {}
    fun startForeground(id: Int, n: Notification, type: Int) {}
    companion object { const val START_NOT_STICKY = 2; const val STOP_FOREGROUND_REMOVE = 1 }
}
