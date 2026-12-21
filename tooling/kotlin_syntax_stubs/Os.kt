package android.os
open class IBinder
class Looper { companion object { fun getMainLooper() = Looper() } }
class Handler(looper: Looper) { fun post(runnable: () -> Unit): Boolean { return true } }
class Build {
    object VERSION { const val SDK_INT = 35 }
    object VERSION_CODES { const val O = 26; const val Q = 29 }
}
