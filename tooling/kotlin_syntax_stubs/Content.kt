package android.content

import android.app.AlarmManager
import android.app.NotificationManager
import android.content.pm.PackageManager
import android.net.Uri

open class ContentResolver {
    var bootCount: Int = 1
}

open class Context {
    companion object {
        const val NOTIFICATION_SERVICE = "notification"
        const val ALARM_SERVICE = "alarm"
        const val MODE_PRIVATE = 0
    }
    open val packageName: String = "com.noryx.mobile"
    open val contentResolver: ContentResolver = ContentResolver()
    open val packageManager: PackageManager = PackageManager()
    private val memoryPreferences = MemorySharedPreferences()
    private val memoryAlarmManager = AlarmManager()
    private val memoryNotificationManager = NotificationManager()
    open fun getSystemService(name: String): Any = when (name) {
        ALARM_SERVICE -> memoryAlarmManager
        else -> memoryNotificationManager
    }
    open fun getSharedPreferences(name: String, mode: Int): SharedPreferences = memoryPreferences
    open fun stopService(intent: Intent): Boolean = true
}

interface SharedPreferences {
    fun getString(key: String, defaultValue: String?): String?
    fun edit(): Editor
    interface Editor {
        fun putString(key: String, value: String?): Editor
        fun commit(): Boolean
    }
}

private class MemorySharedPreferences : SharedPreferences {
    private val values = mutableMapOf<String, String?>()
    override fun getString(key: String, defaultValue: String?): String? = values[key] ?: defaultValue
    override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
        private val pending = mutableMapOf<String, String?>()
        override fun putString(key: String, value: String?): SharedPreferences.Editor { pending[key] = value; return this }
        override fun commit(): Boolean { values.putAll(pending); return true }
    }
}

open class Intent {
    var action: String? = null
    var data: Uri? = null
    var flags: Int = 0
    private val extras = mutableMapOf<String, String>()
    constructor()
    constructor(context: Context, clazz: Class<*>)
    fun setAction(value: String): Intent { action = value; return this }
    fun setData(value: Uri): Intent { data = value; return this }
    fun putExtra(key: String, value: String): Intent { extras[key] = value; return this }
    fun getStringExtra(key: String): String? = extras[key]
    companion object {
        const val FLAG_ACTIVITY_SINGLE_TOP = 1
        const val FLAG_ACTIVITY_CLEAR_TOP = 2
        const val ACTION_BOOT_COMPLETED = "android.intent.action.BOOT_COMPLETED"
    }
}

abstract class BroadcastReceiver {
    abstract fun onReceive(context: Context, intent: Intent)
}
