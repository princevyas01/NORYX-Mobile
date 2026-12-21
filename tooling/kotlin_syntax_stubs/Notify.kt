package androidx.core.app
import android.app.Notification
import android.app.PendingIntent
class NotificationCompat {
    class BigTextStyle { fun bigText(value: CharSequence) = this }
    class Builder(val context: android.content.Context, val channelId: String) {
        fun setSmallIcon(v: Int) = this
        fun setContentTitle(v: CharSequence) = this
        fun setContentText(v: CharSequence) = this
        fun setCategory(v: String) = this
        fun setPriority(v: Int) = this
        fun setOngoing(v: Boolean) = this
        fun setContentIntent(v: PendingIntent?) = this
        fun addAction(icon: Int, title: CharSequence, intent: PendingIntent) = this
        fun setAutoCancel(value: Boolean) = this
        fun setStyle(value: BigTextStyle) = this
        fun build() = Notification()
    }
    companion object { const val CATEGORY_SERVICE = "service"; const val PRIORITY_LOW = 1 }
}
