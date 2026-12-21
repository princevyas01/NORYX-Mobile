package android.provider

import android.content.ContentResolver

/** Test-only facade for Settings.Global.BOOT_COUNT. */
object Settings {
    object Global {
        const val BOOT_COUNT = "boot_count"
        fun getInt(resolver: ContentResolver, name: String, defaultValue: Int): Int =
            if (name == BOOT_COUNT) resolver.bootCount else defaultValue
    }
}
