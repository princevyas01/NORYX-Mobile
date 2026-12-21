class ReminderInputPolicy {
  const ReminderInputPolicy._();

  static const int maximumTitleCharacters = 160;
  static const int maximumBodyCharacters = 2000;
  static const Duration minimumLeadTime = Duration(seconds: 5);
  static const Duration maximumHorizon = Duration(days: 3660);
  static const Duration recoveryLeadTime = Duration(seconds: 6);

  /// Preserves future deadlines, but makes overdue native schedules eligible
  /// for immediate recovery after a process stop or force-stop.
  static DateTime fireAtForRecovery({
    required DateTime originalFireAt,
    required DateTime now,
  }) {
    final earliestSafe = now.add(recoveryLeadTime);
    return originalFireAt.isAfter(now.add(minimumLeadTime))
        ? originalFireAt
        : earliestSafe;
  }

  static void validate({
    required String title,
    required String body,
    required DateTime fireAt,
    required DateTime now,
  }) {
    final normalizedTitle = title.trim();
    if (normalizedTitle.isEmpty ||
        normalizedTitle.length > maximumTitleCharacters) {
      throw ArgumentError(
        'Reminder title must contain 1-$maximumTitleCharacters characters.',
      );
    }
    if (body.length > maximumBodyCharacters) {
      throw ArgumentError(
        'Reminder details exceed the $maximumBodyCharacters-character limit.',
      );
    }
    if (!fireAt.isAfter(now.add(minimumLeadTime))) {
      throw ArgumentError('Choose a future time.');
    }
    if (fireAt.isAfter(now.add(maximumHorizon))) {
      throw ArgumentError(
        'Reminder time exceeds the supported 10-year horizon.',
      );
    }
  }
}
