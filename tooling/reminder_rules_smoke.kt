package com.noryx.mobile

fun main() {
    val now = 1_800_000_000_000L
    ReminderRules.validate("1700000000000_1234", "Study", "Prepare notes", now + 60_000, now)
    check(ReminderRules.stableNotificationId("1700000000000_1234") >= 0)
    check(ReminderRules.stableNotificationId("1700000000000_1234") == ReminderRules.stableNotificationId("1700000000000_1234"))

    val invalid = listOf<() -> Unit>(
        { ReminderRules.validate("bad", "Study", "", now + 60_000, now) },
        { ReminderRules.validate("1700000000000_1234", "  ", "", now + 60_000, now) },
        { ReminderRules.validate("1700000000000_1234", "x".repeat(161), "", now + 60_000, now) },
        { ReminderRules.validate("1700000000000_1234", "Study", "x".repeat(2001), now + 60_000, now) },
        { ReminderRules.validate("1700000000000_1234", "Study", "", now + 5_000L, now) },
        { ReminderRules.validate("1700000000000_1234", "Study", "", now + ReminderRules.MAX_FUTURE_MILLIS + 1, now) },
    )
    invalid.forEach { attempt ->
        var rejected = false
        try { attempt() } catch (_: IllegalArgumentException) { rejected = true }
        check(rejected) { "Expected invalid reminder input to be rejected." }
    }
    println("PASS: 9 native reminder-rule assertions.")
}
