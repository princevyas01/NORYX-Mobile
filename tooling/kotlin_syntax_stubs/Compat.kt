package androidx.core.content
import android.content.Context
import android.content.pm.PackageManager
object ContextCompat { fun checkSelfPermission(c: Context, p: String) = PackageManager.PERMISSION_GRANTED }
