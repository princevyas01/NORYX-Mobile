package com.noryx.mobile

/** Shared limits for the native reminder bridge and its persistent scheduler. */
object ReminderRules {
    const val MAX_PENDING = 256
    const val MAX_TERMINAL = 512
    const val MAX_ID_LENGTH = 96
    const val MAX_TITLE_LENGTH = 160
    const val MAX_BODY_LENGTH = 2_000
    const val MAX_FUTURE_MILLIS = 10L * 366L * 24L * 60L * 60L * 1_000L
    const val MINIMUM_LEAD_MILLIS = 5_000L

    private val idPattern = Regex("^[A-Za-z0-9_-]{8,96}$")

    fun validate(id: String, title: String, body: String, fireAtMillis: Long, nowMillis: Long) {
        require(id.length <= MAX_ID_LENGTH && idPattern.matches(id)) {
            "Reminder identifier is malformed."
        }
        require(title.isNotBlank() && title.length <= MAX_TITLE_LENGTH) {
            "Reminder title must contain 1-$MAX_TITLE_LENGTH characters."
        }
        require(body.length <= MAX_BODY_LENGTH) {
            "Reminder details exceed the $MAX_BODY_LENGTH-character limit."
        }
        require(fireAtMillis - nowMillis > MINIMUM_LEAD_MILLIS) {
            "Reminder time must be more than five seconds in the future."
        }
        require(fireAtMillis - nowMillis <= MAX_FUTURE_MILLIS) {
            "Reminder time exceeds the supported scheduling horizon."
        }
    }

    fun stableNotificationId(id: String): Int {
        // FNV-1a keeps notification identity stable between process restarts.
        var hash = 0x811c9dc5.toInt()
        id.forEach { character ->
            hash = hash xor character.code
            hash *= 0x01000193
        }
        return hash and 0x7fffffff
    }
}
