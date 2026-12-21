package android.content.pm

import android.content.Intent

class PackageManager {
    fun getLaunchIntentForPackage(packageName: String): Intent? = Intent()
    companion object { const val PERMISSION_GRANTED = 0 }
}
object ServiceInfo { const val FOREGROUND_SERVICE_TYPE_MICROPHONE = 128 }
