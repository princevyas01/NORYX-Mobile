# Physical Android test plan

1. Run `python tooling/acceptance_tools.py device --output-dir test-artifacts/device` for read-only USB realme discovery and a serial-redacted report.
2. Review `test-artifacts/device/DEVICE_ACCEPTANCE.md` and raw hardware snapshots; do not share raw reports without reviewing them.
3. After the M009 APK verifier succeeds, explicitly opt in to installation and launch with `python tooling/acceptance_tools.py device --apk build/app/outputs/flutter-apk/app-debug.apk --sdk-root <ANDROID_SDK_ROOT> --install --launch`.
4. Fresh install and first launch. Confirm no microphone access indicator appears unless an explicit voice feature is later armed.
5. Grant notification permission and schedule a reminder. Test while foreground, background, Doze, after process restart, after force-stop/relaunch and after device reboot. Record whether the app reports delivered/missed/blocked accurately. Reminder alarms are inexact and can be delayed by Android/OEM power policy.
6. Deny contacts permission. Confirm contact search fails safely without a crash. Grant permission and test duplicate names.
7. Test call request: exact contact selection, explicit NORYX confirmation, then verify it opens `ACTION_DIAL` without placing a call.
8. Enable Accessibility manually in Settings. Test screen text collection and password field exclusion using safe test screens only.
9. Disable Accessibility and verify safe failure.
10. Test Gemini disabled, missing key, validation, consent cancellation (zero generation request), consent approval, API failure, and offline network denial.
11. Confirm no API request is made when Gemini is not explicitly selected.
12. Verify notes persistence after force-stop/relaunch.
13. Collect battery and thermal data over an extended test only after the voice runtime is implemented. Do not run stress tests before identifying the realme SoC, memory and thermal behavior.

Do not make real calls, send real emails or messages, or perform payments during automated tests.


## Reminder timing and recovery limitation

M008.1 uses `AlarmManager.setAndAllowWhileIdle`, which is an inexact alarm. Android may batch or delay these alarms, particularly in Doze and OEM power-management modes. Reboot recovery, missed-reminder classification and process/force-stop reconciliation have source implementations, but remain unverified on the physical realme handset. Do not represent reminders as guaranteed to fire at the exact requested instant. See the Android `AlarmManager` reference: https://developer.android.com/reference/android/app/AlarmManager.
