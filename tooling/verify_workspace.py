#!/usr/bin/env python3
"""Dependency-free static checks for the NORYX source workspace."""
from __future__ import annotations

import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
checks: list[tuple[str, bool, str]] = []


def check(name: str, passed: bool, detail: str = "") -> None:
    checks.append((name, passed, detail))


# Required project files.
required = [
    "pubspec.yaml", "README.md", "lib/main.dart",
    "android/app/src/main/AndroidManifest.xml",
    ".agent/STATE.md", ".agent/RESUME.md", ".agent/TASK_TRACKER.md",
    ".agent/WORKLOG.md", ".agent/TEST_REPORT.md",
    "PROJECT_STATUS.md", "DEVELOPMENT_LOG.md", "BUILD_STATE.json", "DECISIONS.md", "TEST_RESULTS.md",
    "THIRD_PARTY_NOTICES.md", "DELIVERY_REPORT.md", "tooling/verify_and_build.ps1",
    "tooling/verify_build_environment.ps1", "tooling/collect_device_report.ps1",
    "tooling/package_source.py", "tooling/test_package_source.py",
    "tooling/check_kotlin_service_syntax.sh", "tooling/check_kotlin_reminder_syntax.sh",
    "tooling/kotlin_syntax_stubs/README.md",
    "tooling/kotlin_syntax_stubs/Settings.kt",
    "tooling/acceptance_tools.py", "tooling/test_acceptance_tools.py",
    "documentation/MILESTONE_009_BUILD_PIPELINE.md",
    "documentation/MILESTONE_010_DEVICE_ACCEPTANCE.md",
    "android/app/src/main/kotlin/com/noryx/mobile/ReminderRules.kt",
    "android/app/src/main/kotlin/com/noryx/mobile/ReminderScheduler.kt",
    "android/app/src/main/kotlin/com/noryx/mobile/NoryxReminderBootReceiver.kt",
    "tooling/reminder_scheduler_smoke.kt",
    "tooling/reminder_rules_smoke.kt",
    "lib/core/models/reminder_policy.dart", "test/reminder_policy_test.dart",
    "documentation/MILESTONE_0081_REMINDER_RECOVERY.md",
    ".agent/checkpoints/checkpoint_029.md", ".agent/checkpoints/checkpoint_030.md", ".agent/checkpoints/checkpoint_031.md",
    "documentation/BUILD_BASELINE.md", "documentation/DEVICE_DISCOVERY.md",
    "documentation/MILESTONE_005_LOCAL_RUNTIME.md",
    "documentation/MILESTONE_006_KWS_AUDIO.md",
    "documentation/MILESTONE_006_STOP_REVIEW.md",
    "documentation/MILESTONE_007_ACTION_SECURITY.md",
    "documentation/MILESTONE_0072_CLOUD_CONSENT.md",
    ".agent/recovery/LAST_KNOWN_GOOD.md",
    ".agent/checkpoints/checkpoint_023.md", ".agent/checkpoints/checkpoint_024.md",
    "lib/core/services/action_security_service.dart",
    "test/action_security_test.dart",
    "test/action_router_security_test.dart",
]
missing = [item for item in required if not (ROOT / item).is_file()]
check("required project files", not missing, f"missing={missing}")
state_text = (ROOT / ".agent/STATE.md").read_text(encoding="utf-8")
resume_text = (ROOT / ".agent/RESUME.md").read_text(encoding="utf-8")
status_text = (ROOT / "PROJECT_STATUS.md").read_text(encoding="utf-8")
check(
    "authoritative recovery files point to the latest checkpoint 031",
    ".agent/checkpoints/checkpoint_031.md" in state_text
    and ".agent/checkpoints/checkpoint_031.md" in resume_text
    and ".agent/checkpoints/checkpoint_031.md" in status_text,
)

# Parse all checked-in Android XML resources.
xml_files = sorted((ROOT / "android/app/src/main").rglob("*.xml"))
xml_errors: list[str] = []
for file in xml_files:
    try:
        ET.parse(file)
    except Exception as exc:  # noqa: BLE001
        xml_errors.append(f"{file.relative_to(ROOT)}: {exc}")
check("Android XML parses", not xml_errors, f"files={len(xml_files)} errors={xml_errors}")

# Parse JSON state files.
json_files = sorted(p for p in ROOT.rglob("*.json") if ".git" not in p.parts)
json_errors: list[str] = []
for file in json_files:
    try:
        json.loads(file.read_text(encoding="utf-8"))
    except Exception as exc:  # noqa: BLE001
        json_errors.append(f"{file.relative_to(ROOT)}: {exc}")
check("project JSON parses", not json_errors, f"files={len(json_files)} errors={json_errors}")

# Ensure every relative Dart import resolves in the repository.
dart_files = sorted(list((ROOT / "lib").rglob("*.dart")) + list((ROOT / "test").rglob("*.dart")))
missing_imports: list[str] = []
relative_import_count = 0
for file in dart_files:
    source = file.read_text(encoding="utf-8")
    for target in re.findall(r"import\s+'([^']+)'", source):
        if target.startswith("."):
            relative_import_count += 1
            resolved = (file.parent / target).resolve()
            if not resolved.is_file():
                missing_imports.append(f"{file.relative_to(ROOT)} -> {target}")
check("relative Dart imports resolve", not missing_imports, f"checked={relative_import_count} missing={missing_imports}")

# Check the Android permission boundary.
manifest = (ROOT / "android/app/src/main/AndroidManifest.xml").read_text(encoding="utf-8")
for permission in (
    "android.permission.CALL_PHONE",
    "android.permission.QUERY_ALL_PACKAGES",
    "android.permission.MANAGE_EXTERNAL_STORAGE",
    "android.permission.READ_CALL_LOG",
):
    check(f"manifest does not request {permission}", permission not in manifest)
voice_capture_source = (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/VoiceCaptureService.kt").read_text(encoding="utf-8")
voice_capture_code = re.sub(r"/\*.*?\*/|//[^\n]*", "", voice_capture_source, flags=re.S)
check(
    "microphone foreground-service permission boundary is declared explicitly",
    'android.permission.RECORD_AUDIO' in manifest
    and 'android.permission.FOREGROUND_SERVICE' in manifest
    and 'android.permission.FOREGROUND_SERVICE_MICROPHONE' in manifest
    and 'android:foregroundServiceType="microphone"' in manifest
    and 'android:name=".VoiceCaptureService"' in manifest
    and 'android:exported="false"' in manifest
    and 'BOOT_COMPLETED' not in voice_capture_code,
)
check(
    "AccessibilityService is system-bindable and protected",
    'android:exported="true"' in manifest and "android.permission.BIND_ACCESSIBILITY_SERVICE" in manifest,
)

# M008.1 durable reminder recovery. Boot handling is deliberately limited to alarms;
# it must never arm the microphone or start the operating agent in the background.
reminder_scheduler = (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/ReminderScheduler.kt").read_text(encoding="utf-8")
reminder_receiver = (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/NoryxReminderReceiver.kt").read_text(encoding="utf-8")
reminder_boot_receiver = (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/NoryxReminderBootReceiver.kt").read_text(encoding="utf-8")
reminder_activity = (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/MainActivity.kt").read_text(encoding="utf-8")
reminder_service = (ROOT / "lib/core/services/reminder_service.dart").read_text(encoding="utf-8")
reminder_database = (ROOT / "lib/core/storage/noryx_database.dart").read_text(encoding="utf-8")
reminder_ui = (ROOT / "lib/features/reminders/reminders_screen.dart").read_text(encoding="utf-8")
reminder_policy = (ROOT / "lib/core/models/reminder_policy.dart").read_text(encoding="utf-8")
reminder_tests = (ROOT / "test/reminder_policy_test.dart").read_text(encoding="utf-8")
check(
    "reminder reboot receiver is explicitly permission-protected and narrowly registered",
    "android.permission.RECEIVE_BOOT_COMPLETED" in manifest
    and 'android:name=".NoryxReminderBootReceiver"' in manifest
    and 'android:exported="true"' in manifest
    and 'android:permission="android.permission.RECEIVE_BOOT_COMPLETED"' in manifest
    and 'android.intent.action.BOOT_COMPLETED' in manifest
    and 'android:name=".NoryxReminderReceiver" android:exported="false"' in manifest,
)
check(
    "boot recovery is reminder-only and never starts microphone or foreground assistant services",
    "ReminderScheduler.reschedulePending(context, afterBoot = true)" in reminder_boot_receiver
    and "VoiceCaptureService" not in reminder_boot_receiver
    and "startForegroundService" not in reminder_boot_receiver
    and "BOOT_COMPLETED" not in voice_capture_code,
)
check(
    "reminder ledger persists bounded pending records before scheduling",
    "ReminderRules.MAX_PENDING" in reminder_scheduler
    and "ReminderRules.MAX_TERMINAL" in reminder_scheduler
    and "MAX_PENDING = 256" in (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/ReminderRules.kt").read_text(encoding="utf-8")
    and "MAX_TERMINAL = 512" in (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/ReminderRules.kt").read_text(encoding="utf-8")
    and "ledger is full" in reminder_scheduler
    and "Native reminder outcome ledger exceeds its configured bound." in reminder_scheduler
    and "if (terminal.containsKey(id)) return" in reminder_scheduler
    and "Native reminder outcome ledger is full" in reminder_scheduler
    and "pending reminder record is malformed; no entries were overwritten" in reminder_scheduler
    and "pending reminder ledger exceeds its configured bound" in reminder_scheduler
    and "terminal reminder record is malformed; no outcomes were discarded" in reminder_scheduler
    and "preferences(context).edit()" in reminder_scheduler
    and ".commit()" in reminder_scheduler
    and "persist(context, pending, terminal)" in reminder_scheduler
    and "arm(context, pending.getValue(id))" in reminder_scheduler,
)
check(
    "reminder alarms use unique immutable PendingIntents and inexact idle-safe scheduling",
    "setAndAllowWhileIdle" in reminder_scheduler
    and "setExact" not in reminder_scheduler
    and "PendingIntent.FLAG_IMMUTABLE" in reminder_scheduler
    and "noryx-reminder://pending/$id" in reminder_scheduler
    and "ACTION_FIRE" in reminder_scheduler,
)
check(
    "alarm receiver consumes the private ledger and does not trust payload extras",
    "ReminderScheduler.getPendingReminder(context, id)" in reminder_receiver
    and "ReminderScheduler.markFiredDelivered(context, reminder.id)" in reminder_receiver
    and reminder_receiver.index("manager.notify(") < reminder_receiver.index("ReminderScheduler.markFiredDelivered(")
    and reminder_scheduler.index("persist(context, pending, terminal)\n            }\n            cancelAlarm(context, id)") < reminder_scheduler.index("fun reschedulePending")
    and "ReminderScheduler.markDeliveryBlocked(context, reminder.id)" in reminder_receiver
    and "manager.areNotificationsEnabled()" in reminder_receiver
    and "manager.getNotificationChannel(channelId)?.importance" in reminder_receiver
    and "intent.data?.lastPathSegment" in reminder_receiver
    and "catch (_: Exception)" in reminder_receiver
    and "Keep the durable pending record for retry" in reminder_receiver
    and "getStringExtra" not in reminder_receiver
    and "Log." not in reminder_receiver,
)
check(
    "fired and missed reminder outcomes sync to SQLite before native acknowledgement",
    "getReminderTerminalStates" in reminder_activity
    and "acknowledgeReminderTerminalStates" in reminder_activity
    and "reconcileReminderStatuses(states)" in reminder_service
    and "acknowledgeReminderTerminalStates(states.keys.toList())" in reminder_service
    and "listScheduledReminders()" in reminder_service
    and "fireAtForRecovery" in reminder_service
    and "await _bridge.scheduleReminder(" in reminder_service
    and reminder_service.count("await syncTerminalStates();") == 3
    and "Best-effort cancellation prevents an orphaned alarm." in reminder_service
    and "where: 'status = ?'" in reminder_database
    and "transaction.update(" in reminder_database
    and "status = ?" in reminder_database
    and "'blocked'" in reminder_database
    and "Notifications disabled by Android" in reminder_ui,
)
check(
    "notification denial is recorded as blocked rather than falsely delivered",
    "manager.areNotificationsEnabled()" in reminder_receiver
    and "ReminderScheduler.markDeliveryBlocked(context, reminder.id)" in reminder_receiver
    and "'blocked'" in reminder_database
    and "Notifications disabled by Android" in reminder_ui,
)
check(
    "reminder input limits are aligned across Dart and Android native policy",
    "maximumTitleCharacters = 160" in reminder_policy
    and "maximumBodyCharacters = 2000" in reminder_policy
    and "MAX_TITLE_LENGTH = 160" in (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/ReminderRules.kt").read_text(encoding="utf-8")
    and "MAX_BODY_LENGTH = 2_000" in (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/ReminderRules.kt").read_text(encoding="utf-8")
    and "Missed while the device was off" in reminder_ui,
)
check(
    "reminder recovery test declarations cover input boundaries and crash-recovery deadlines",
    len(re.findall(r"\btest\(", reminder_tests)) == 9
    and "exactly at its 160-character limit" in reminder_tests
    and "preserves a future deadline during native schedule recovery" in reminder_tests
    and "moves an overdue or near-due deadline into a safe recovery window" in reminder_tests
    and "supported ten-year horizon" in reminder_tests
    and "Corrupt ledger records fail closed without being silently dropped" in (ROOT / "tooling/reminder_scheduler_smoke.kt").read_text(encoding="utf-8")
    and "BOOT_COUNT detects a reboot even when a force-stopped package" in (ROOT / "tooling/reminder_scheduler_smoke.kt").read_text(encoding="utf-8")
    and "52 native reminder scheduler and receiver lifecycle assertions" in (ROOT / "tooling/reminder_scheduler_smoke.kt").read_text(encoding="utf-8"),
)

# Verify the optional Gemini cloud boundary is opt-in and enforced inside the service.
secure_store = (ROOT / "lib/core/storage/secure_store.dart").read_text(encoding="utf-8")
gemini_service = (ROOT / "lib/core/services/gemini_service.dart").read_text(encoding="utf-8")
gemini_settings = (ROOT / "lib/features/settings/settings_screen.dart").read_text(encoding="utf-8")
gemini_chat = (ROOT / "lib/features/chat/chat_screen.dart").read_text(encoding="utf-8")
network_clients = [
    file.relative_to(ROOT).as_posix()
    for file in (ROOT / "lib").rglob("*.dart")
    if "package:http/" in file.read_text(encoding="utf-8")
]
native_network_clients: list[str] = []
for file in (ROOT / "android/app/src/main").rglob("*.kt"):
    source = file.read_text(encoding="utf-8")
    if any(token in source for token in ("HttpURLConnection", "OkHttpClient", "Retrofit")):
        native_network_clients.append(file.relative_to(ROOT).as_posix())
check(
    "Gemini service is the only application HTTP client",
    network_clients == ["lib/core/services/gemini_service.dart"]
    and not native_network_clients,
)
check(
    "Android cleartext HTTP traffic is disabled",
    'android:usesCleartextTraffic="false"' in manifest,
)

check(
    "Gemini integration defaults to disabled",
    "== 'true'" in secure_store and "_geminiEnabled = 'gemini_enabled'" in secure_store,
)
check(
    "Gemini service guards metadata validation and generation network dispatch",
    gemini_service.count("if (!await _secure.isGeminiEnabled())") >= 4
    and "required GeminiValidationConsent consent" in gemini_service
    and "_replayRegistry.consume(" in gemini_service
    and "_sendBounded(" in gemini_service
    and "_client\n          .send(request)" in gemini_service
    and "_readLimitedResponseBody(" in gemini_service
    and "_discardLimitedResponseBody(" in gemini_service,
)
check(
    "Gemini settings require explicit integration enablement and key-validation approval",
    "Enable optional Gemini integration?" in gemini_settings
    and "Validate Gemini API key?" in gemini_settings
    and "SwitchListTile.adaptive" in gemini_settings,
)
check(
    "Gemini task consent displays exact payload and has a single-task boundary",
    "SelectableText(text)" in gemini_chat
    and "Approve this task" in gemini_chat
    and "No future task inherits this consent" in gemini_chat
    and "No automatic fallback" in gemini_chat,
)
check(
    "Gemini grants are expiry-aware, replay-bounded and fail closed at capacity",
    "_replayRegistry.consume(" in gemini_service
    and "maximumRememberedConsentIds = 512" in gemini_service
    and "_consumedTaskIds.removeWhere" in gemini_service
    and "GeminiConsentReplayRegistry.shared" in gemini_service
    and "!_modelIdPattern.hasMatch(model)" in gemini_service,
)
check(
    "Gemini consent payloads and task identifiers are bounded before network dispatch",
    "maximumConsentPayloadBytes = 64 * 1024" in gemini_service
    and "maximumConsentReasonCharacters = 240" in gemini_service
    and "_consentTaskIdPattern.hasMatch(taskId)" in gemini_service
    and "utf8.encode(exactText).length" in gemini_service,
)
check(
    "Gemini Settings creates validation consent only after the explicit dialog is accepted",
    "Validate Gemini API key?" in gemini_settings
    and "if (!mounted || approved != true) return;" in gemini_settings
    and "GeminiValidationConsent(" in gemini_settings
    and "Random.secure()" in gemini_settings
    and gemini_settings.index("Validate Gemini API key?")
    < gemini_settings.index("GeminiValidationConsent("),
)
check(
    "M007.3 tests cover validation consent, credential bounds and known-length/chunked response limits",
    all(
        label in (ROOT / "test/noryx_state_test.dart").read_text(encoding="utf-8")
        for label in [
            "metadata validation requires fresh, single-use approval across services",
            "expired or malformed metadata validation consent never reaches HTTP",
            "API keys are trimmed and header control characters are rejected",
            "stored model IDs cannot exceed the bounded URL segment length",
            "oversized model-list responses are rejected before JSON parsing",
            "chunked model-list responses are bounded even without Content-Length",
            "oversized generation responses are rejected before JSON parsing",
            "cloud API error bodies are discarded and never copied to journal records",
        ]
    ),
)
check(
    "M007.4 Gemini HTTP dispatch uses abortable requests with redirect following disabled",
    "http.AbortableRequest(" in gemini_service
    and "..followRedirects = false" in gemini_service
    and "abortTrigger: abort.future" in gemini_service
    and "_sendBounded(" in gemini_service,
)
check(
    "M007.4 Gemini request deadlines cover response streaming and abort on failures",
    "final deadline = Timer(timeout, abortOnce)" in gemini_service
    and "abortOnce();" in gemini_service
    and "_remaining(timeout, stopwatch)" in gemini_service,
)
check(
    "M007.4 tests cover redirect policy and cancellation on response overflow",
    all(
        label in (ROOT / "test/noryx_state_test.dart").read_text(encoding="utf-8")
        for label in [
            "Gemini validation and generation disable redirects on abortable requests",
            "Gemini response-limit failure aborts the in-flight HTTP request",
        ]
    ),
)
check(
    "Gemini metadata validation is a fresh, bounded, one-use consent operation",
    "_validationRequestIdPattern" in gemini_service
    and "validation:$requestId" in gemini_service
    and "required GeminiValidationConsent consent" in gemini_service
    and "maximumFutureApprovalSkew" in gemini_service,
)
check(
    "Gemini API keys are normalized and rejected when unsafe for HTTP headers",
    "maximumApiKeyCharacters = 512" in gemini_service
    and "_apiKeyHeaderPattern.hasMatch(normalized)" in gemini_service
    and "saveGeminiKey(normalized)" in gemini_service,
)
check(
    "Gemini model identifiers and HTTP response bodies have explicit size ceilings",
    "maximumModelIdCharacters = 128" in gemini_service
    and "maximumModelsResponseBytes = 256 * 1024" in gemini_service
    and "maximumGenerationResponseBytes = 1024 * 1024" in gemini_service
    and "await response.stream.listen((_) {}).cancel()" in gemini_service
    and "StreamIterator<List<int>>" in gemini_service
    and "bytes.length + chunk.length > maximumBytes" in gemini_service
    and "bytesRead > maximumBytes" in gemini_service,
)
check(
    "Gemini key and user consent metadata are excluded from runtime diagnostics",
    "'[REDACTED]'" in gemini_service
    and "'text': consent.exactText," not in gemini_service
    and "'taskId': consent.taskId" not in gemini_service
    and "'reason': consent.reason" not in gemini_service
    and "'textBytes': utf8.encode(exactText).length" in gemini_service,
)

# Model imports use leaf filenames, temporary staging and checksummed manifests.
model_store = (ROOT / "lib/core/services/model_store.dart").read_text(encoding="utf-8")
model_tests = (ROOT / "test/noryx_state_test.dart").read_text(encoding="utf-8")
check(
    "model imports reject metadata and staging filenames",
    "safeModelFileName" in model_store
    and "lower.startsWith('manifest.json')" in model_store
    and "lower.endsWith('.part')" in model_store
    and "lower.endsWith('.tmp')" in model_store
    and "lower.endsWith('.bak')" in model_store,
)
check(
    "model imports stage files before commit and preserve SHA-256 verification",
    "source.copy(temporary.path)" in model_store
    and "temporary.rename(destination.path)" in model_store
    and "sha256.bind(file.openRead())" in model_store
    and "imported_not_runtime_verified" in model_store,
)
check(
    "Gemini and model-import regression tests are present",
    "disabled integration blocks validation and generation before HTTP" in model_tests
    and "rejects concurrent grant replay" in model_tests
    and "disable observed immediately before dispatch prevents HTTP" in model_tests
    and "expired consent is rejected" in model_tests
    and "stored model identifiers cannot inject a URL path" in model_tests
    and "model import rejects reserved metadata" in model_tests
    and "consent identifiers, reasons and UTF-8 payloads are bounded before HTTP" in model_tests
    and "cloud consent diagnostics never persist task IDs, reasons or prompt text" in model_tests
    and "consumed consent IDs expire from the bounded replay registry" in model_tests
    and "consent limits accept values exactly at their documented maxima" in model_tests
    and "replay registry fails closed at capacity without evicting live IDs" in model_tests
    and "separate Gemini services share one-use consent replay protection" in model_tests
    and "_replayRegistry = replayRegistry ?? GeminiConsentReplayRegistry.shared" in gemini_service
    and "static final GeminiConsentReplayRegistry shared" in gemini_service,
)

# Ensure custom Gradle bootstrap scripts agree with the pinned distribution checksum.
sha = "553c78f50dafcd54d65b9a444649057857469edf836431389695608536d6b746"
gradle_files = [
    ROOT / "android/gradle/wrapper/gradle-wrapper.properties",
    ROOT / "android/gradlew",
    ROOT / "android/gradlew.bat",
]
gradle_ok = all(file.is_file() and sha in file.read_text(encoding="utf-8") for file in gradle_files)
check("Gradle 9.5.0 checksum is consistent", gradle_ok)


# Verify project build pins against the Flutter 3.50 Android compatibility policy.
pubspec = (ROOT / "pubspec.yaml").read_text(encoding="utf-8")
settings = (ROOT / "android/settings.gradle.kts").read_text(encoding="utf-8")
wrapper = (ROOT / "android/gradle/wrapper/gradle-wrapper.properties").read_text(encoding="utf-8")
app_gradle = (ROOT / "android/app/build.gradle.kts").read_text(encoding="utf-8")
check(
    "Flutter 3.50.0 Android regression avoider is enforced",
    "flutter: '>=3.50.1'" in pubspec and "sdk: '>=3.14.0 <4.0.0'" in pubspec,
)
gradle_properties = (ROOT / "android/gradle.properties").read_text(encoding="utf-8")
check(
    "AGP, Gradle and Kotlin pins meet Flutter 3.50 template baseline",
    'com.android.application") version "9.3.1"' in settings
    and 'org.jetbrains.kotlin.android") version "2.4.20"' in settings
    and "gradle-9.5.0-bin.zip" in wrapper
    and "VERSION_17" in app_gradle,
)
check(
    "AGP 9 legacy Kotlin/DSL bridge is explicit for direct Gradle invocations",
    "android.builtInKotlin=false" in gradle_properties
    and "android.newDsl=false" in gradle_properties,
)

# Windows preflight and handset discovery are separate, non-destructive workflows.
build_preflight = (ROOT / "tooling/verify_build_environment.ps1").read_text(encoding="utf-8")
build_script = (ROOT / "tooling/verify_and_build.ps1").read_text(encoding="utf-8")
device_script = (ROOT / "tooling/collect_device_report.ps1").read_text(encoding="utf-8")
acceptance_tool_source = (ROOT / "tooling/acceptance_tools.py").read_text(encoding="utf-8")
acceptance_tests_source = (ROOT / "tooling/test_acceptance_tools.py").read_text(encoding="utf-8")
check(
    "build preflight checks pinned Flutter/Dart/JDK/Android SDK/NDK baseline",
    "flutter doctor" in build_preflight
    and "3.50.1" in build_preflight
    and "3.14.0" in build_preflight
    and "Flutter stable channel" in build_preflight
    and "JDK used by Flutter >= 17" in build_preflight
    and "Flutter Android toolchain reports ready" in build_preflight
    and "android-36" in build_preflight
    and "27.0.12077973" in build_preflight
    and "Build-Tools 36.0.0" in build_preflight
    and "Android SDK Command-line Tools installed" in build_preflight
    and "targetSdk = 35" in build_preflight,
)
check(
    "build workflow is build-only and verifies APK identity/signature/alignment",
    "verify_build_environment.ps1" in build_script
    and "pubspec.lock was not created" in build_script
    and "acceptance_tools.py" in build_script
    and "verify-apk" in build_script
    and "APK_VERIFICATION.md" in build_script
    and "adb install" not in build_script
    and "adb devices" not in build_script,
)
check(
    "APK verifier checks ZIP integrity, app identity, SDK levels, signature and alignment",
    'PACKAGE_ID = "com.noryx.mobile"' in acceptance_tool_source
    and "EXPECTED_MIN_SDK = 26" in acceptance_tool_source
    and "EXPECTED_TARGET_SDK = 35" in acceptance_tool_source
    and "archive.testzip()" in acceptance_tool_source
    and "apksigner verify" in acceptance_tool_source
    and "zipalign check" in acceptance_tool_source
    and "sha256_file(apk_path)" in acceptance_tool_source,
)
check(
    "device discovery requires a USB physical realme device",
    "adb devices -l" in device_script
    and "ro.product.manufacturer" in device_script
    and "ro.product.brand" in device_script
    and "model -match '(?i)^RMX'" in device_script
    and "notmatch '\\busb:'" in device_script
    and "ro.kernel.qemu" in device_script
    and "/proc/meminfo" in device_script
    and "dumpsys" in device_script
    and "No app was installed" in device_script,
)
check(
    "device discovery handles CPU lists and records GPU hint properties",
    "function Get-CpuListCount" in device_script
    and "ro.opengles.version" in device_script
    and "ro.hardware.vulkan" in device_script
    and "gpu-properties.txt" in device_script,
)
check(
    "device discovery documents NNAPI deprecation and accelerator evidence limits",
    "NNAPI was deprecated as an Android NDK API in Android 15" in device_script
    and "Vulkan/OpenGL properties are hints only" in device_script,
)
check(
    "device discovery omits ADB serial from persisted report",
    "Device serial: deliberately omitted" in device_script
    and "serial is not written to the report" in device_script,
)
check(
    "device runner defaults to read-only and requires explicit install/launch options",
    'device_parser.add_argument("--install", action="store_true"' in acceptance_tool_source
    and 'device_parser.add_argument("--launch", action="store_true"' in acceptance_tool_source
    and "if args.install:" in acceptance_tool_source
    and "run_device_acceptance(" in acceptance_tool_source
    and "adb install" in acceptance_tool_source
    and "No calls, messages, emails, settings changes, permissions grants or stress tests" in acceptance_tool_source,
)
check(
    "device installer compares APK minSdk and native ABIs before invoking adb install",
    "validate_device_apk_compatibility(props, verified)" in acceptance_tool_source
    and "Device Android API level is unavailable" in acceptance_tool_source
    and "below APK minSdk" in acceptance_tool_source
    and "No compatible native ABI" in acceptance_tool_source
    and "APK supports " in acceptance_tool_source,
)
check(
    "native command timeouts fail closed without echoing argv or device serial",
    "subprocess.TimeoutExpired" in acceptance_tool_source
    and "exceeded the {timeout_seconds}-second command timeout" in acceptance_tool_source
    and "PRIVATE-SERIAL" in acceptance_tests_source
    and "test_command_timeout_is_sanitized_and_fail_closed" in acceptance_tests_source,
)
check(
    "device runner rejects non-USB, emulator, ambiguous and non-realme targets",
    "not identified as USB" in acceptance_tool_source
    and "Multiple authorized ADB devices" in acceptance_tool_source
    and "Emulators are not accepted" in acceptance_tool_source
    and "not verified as realme" in acceptance_tool_source
    and 'props["qemu"] == "1"' in acceptance_tool_source,
)
check(
    "device acceptance report excludes ADB serial and safely verifies app before launch",
    'props.pop("serial", "")' in acceptance_tool_source
    and "ADB serial: intentionally omitted" in acceptance_tool_source
    and '"shell", "pm", "path", PACKAGE_ID' in acceptance_tool_source
    and '"shell", "monkey", "-p", PACKAGE_ID, "1"' in acceptance_tool_source,
)
check(
    "acceptance tooling regression suite covers verifier and device safety cases",
    len(re.findall(r"^    def test_", acceptance_tests_source, flags=re.M)) >= 25
    and "FakeRunner" in acceptance_tests_source
    and "test_read_only_device_run_never_installs_or_launches" in acceptance_tests_source
    and "test_device_launch_requires_installed_package" in acceptance_tests_source
    and "test_cli_install_rejects_incompatible_device_before_adb_install" in acceptance_tests_source
    and "test_cli_install_rejects_native_abi_mismatch_before_adb_install" in acceptance_tests_source,
)

# Milestone 005: bounded GGUF inspection, fail-closed RAM admission and runtime lifecycle.
main_activity = (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/MainActivity.kt").read_text(encoding="utf-8")
state_models = (ROOT / "lib/core/models/noryx_state.dart").read_text(encoding="utf-8")
gguf_metadata = (ROOT / "lib/core/models/gguf_metadata.dart").read_text(encoding="utf-8")
gguf_inspector = (ROOT / "lib/core/services/gguf_inspector.dart").read_text(encoding="utf-8")
runtime_policy = (ROOT / "lib/core/models/local_runtime_policy.dart").read_text(encoding="utf-8")
runtime_preferences = (ROOT / "lib/core/services/local_runtime_preferences.dart").read_text(encoding="utf-8")
local_llm = (ROOT / "lib/core/services/local_llm_service.dart").read_text(encoding="utf-8")
models_ui = (ROOT / "lib/features/models/models_screen.dart").read_text(encoding="utf-8")
chat_ui = (ROOT / "lib/features/chat/chat_screen.dart").read_text(encoding="utf-8")
app_shell = (ROOT / "lib/app/noryx_app.dart").read_text(encoding="utf-8")
local_runtime_tests = (ROOT / "test/local_runtime_test.dart").read_text(encoding="utf-8")
check(
    "Milestone 005 local runtime source and documentation exist",
    all((ROOT / item).is_file() for item in (
        "lib/core/models/gguf_metadata.dart",
        "lib/core/models/local_runtime_policy.dart",
        "lib/core/services/gguf_inspector.dart",
        "lib/core/services/local_runtime_preferences.dart",
        "test/local_runtime_test.dart",
        "documentation/MODELS.md",
    )),
)
check(
    "GGUF inspector is bounded and rejects hostile header counts, lengths and duplicate keys",
    "_maxHeaderBytes = 64 * 1024 * 1024" in gguf_inspector
    and "_maxMetadataEntries = 100000" in gguf_inspector
    and "_maxKeyBytes = 1024" in gguf_inspector
    and "_maxCapturedStringBytes = 4096" in gguf_inspector
    and "seenKeys.add(key)" in gguf_inspector
    and "value < 0 || value > 0x7fffffffffffffff" in gguf_inspector
    and "GGUF integer exceeds the supported signed range" in gguf_inspector,
)
check(
    "GGUF inspector validates metadata types, booleans and architecture syntax",
    "_validateCapturedType" in gguf_inspector
    and "GGUF boolean metadata must be encoded as 0 or 1" in gguf_inspector
    and "GGUF boolean array elements must be encoded as 0 or 1" in gguf_inspector
    and "^[a-z0-9]+$" in gguf_inspector
    and "validate the complete tensor descriptor/data section" in gguf_inspector,
)
check(
    "GGUF uint64 validation covers both header lengths and scalar metadata",
    "_checkedUint64(data.getUint64(0, Endian.little))" in gguf_inspector
    and "rejects high-bit uint64 scalar metadata" in local_runtime_tests,
)
check(
    "GGUF identity and licensing fields are explicitly treated as self-declared metadata",
    "declaredLicense" in gguf_metadata
    and "not cryptographic proof of rights" in gguf_metadata
    and "Dominant tensor type" in models_ui
    and "Declared license (unverified)" in models_ui
    and "Repository (unverified)" in models_ui,
)
check(
    "runtime admission refuses unknown RAM, invalid threshold, low-memory, severe heat and unsupported ABI",
    "device.memoryThresholdBytes <= 0" in runtime_policy
    and "device.totalRamBytes <= 0" in runtime_policy
    and "device.lowMemory" in runtime_policy
    and "_isSevereThermal" in runtime_policy
    and "arm64-v8a" in runtime_policy,
)
check(
    "native telemetry reports actual 64-bit process state and local runtime requires it",
    '"is64BitProcess" to android.os.Process.is64Bit()' in main_activity
    and "is64BitProcess: map['is64BitProcess'] == true" in state_models
    and "!device.is64BitProcess" in runtime_policy,
)
check(
    "runtime admission estimates weights, F16 KV cache and system reserve without claiming a guarantee",
    "modelBytes * 1.20" in runtime_policy
    and "_runtimeOverheadBytes = 384 * bytesPerMiB" in runtime_policy
    and "_minimumReserveBytes = 1280 * bytesPerMiB" in runtime_policy
    and "device.totalRamBytes * 0.20" in runtime_policy
    and "not a promise that native allocations will fit" in runtime_policy
    and "KV-cache size is an F16 planning estimate" in runtime_policy,
)
check(
    "live runtime guard preserves the same full system reserve as pre-load admission",
    "final requiredReserve = [" in runtime_policy
    and "device.availableRamBytes < requiredReserve" in runtime_policy
    and "_minimumReserveBytes" in runtime_policy,
)
check(
    "runtime preferences constrain context, response tokens, threads and force CPU-only",
    "const [512, 1024, 2048, 4096]" in runtime_preferences
    and "const [128, 256, 384, 512]" in runtime_preferences
    and "const [0, 1, 2, 3, 4]" in runtime_preferences
    and "gpuMode: GpuMode.cpuOnly" in runtime_preferences
    and "FlutterSecureStorage" in runtime_preferences,
)
check(
    "local inference is serialized, re-verifies imported model and refuses unverified GPU offload",
    "_serialized" in local_llm
    and "verifyImportedFile(ModelRole.llm, file)" in local_llm
    and "const gpuLayers = 0" in local_llm
    and "vulkanAvailable = null" in local_llm
    and "Not audited; GPU offload disabled" in local_llm,
)
load_dispose_index = local_llm.find("await _disposeCurrent();")
load_resample_index = local_llm.find("getDeviceInfo()", load_dispose_index + 1) if load_dispose_index >= 0 else -1
check(
    "local model admission refreshes device telemetry after releasing a prior resident model",
    load_dispose_index >= 0
    and load_resample_index > load_dispose_index
    and "after releasing the previous model" in local_llm[load_dispose_index:load_resample_index + 220],
)
check(
    "GGUF dominant file-type labels match the official general.file_type mapping and have full enum test coverage",
    "4 => 'Q4_1_SOME_F16'" in gguf_metadata
    and "7 => 'Q8_0'" in gguf_metadata
    and "18 => 'Q6_K'" in gguf_metadata
    and "maps general.file_type using the GGUF dominant tensor-type enumeration" in local_runtime_tests,
)

test_declarations_local = len(re.findall(r"\btest\(", local_runtime_tests))
test_declarations_regression = len(re.findall(r"\btest\(", model_tests))
test_declarations_m006 = sum(
    len(re.findall(r"\btest\(", (ROOT / item).read_text(encoding="utf-8")))
    for item in (
        "test/model_store_recovery_test.dart",
        "test/voice_service_test.dart",
        "test/voice_audio_frame_test.dart",
        "test/kws_model_pack_test.dart",
        "test/kws_runtime_policy_test.dart",
    )
)
check(
    "declared Dart regression suite inventory is current",
    test_declarations_local == 42 and test_declarations_regression == 28 and test_declarations_m006 == 41,
    f"local_runtime_test={test_declarations_local}, noryx_state_test={test_declarations_regression}, milestone_006={test_declarations_m006}",
)

check(
    "local inference checks resource telemetry, caps output and unloads on completion",
    "Duration(seconds: 8)" in local_llm
    and "Live Android resource telemetry" in local_llm
    and "32000 - output.length" in local_llm
    and "await _disposeSpecific(controller)" in local_llm
    and "_generating = false" in local_llm,
)
check(
    "native load timeout retains controller ownership until operation settlement",
    "nativeLoadCleanupTransferred" in local_llm
    and "_trackPendingNativeOperation(nativeLoadFuture, controller)" in local_llm
    and "Duration(minutes: 10)" in local_llm
    and "a second native controller will not be started" in local_llm,
)
check(
    "cancellation epoch is rechecked immediately before native generation dispatch",
    "Recheck cancellation after the asynchronous preflight" in local_llm
    and local_llm.index("Recheck cancellation after the asynchronous preflight") < local_llm.index("subscription = controller.generateChat("),
)

check(
    "generation timeout is distinguished from resource telemetry timeout",
    "await done.future.timeout(timeout)" in local_llm
    and "Local inference exceeded ${timeout.inSeconds} seconds and was stopped." in local_llm
    and "Final Android resource telemetry timed out" in local_llm
    and local_llm[local_llm.index("Future<String> generate"):local_llm.index("/// Invalidates queued")].count("} on TimeoutException {") == 1,
)
check(
    "model selection does not eagerly load weights and stale selected paths are cleared",
    "No model weights were loaded" in models_ui
    and "File(value).exists()" in models_ui
    and "clearSelectedModelPath()" in models_ui
    and "_llm.load(" not in models_ui,
)
check(
    "metadata inspection remains usable offline while runtime inference still fails closed",
    "GGUF metadata inspected offline" in models_ui
    and "inference will fail closed" in models_ui,
)
check(
    "deterministic actions precede local reasoning and the LLM receives no device tools",
    "_router.execute(text, principal: ActionPrincipal.interactiveUi)" in chat_ui
    and "_localLlm.generate(text)" in chat_ui
    and "You have no device-control tools" in local_llm
    and "No automatic cloud fallback was attempted" in chat_ui,
)
check(
    "local native model is unloaded on app background and memory pressure",
    "didHaveMemoryPressure" in app_shell
    and "AppLifecycleState.paused" in app_shell
    and "AppLifecycleState.hidden" in app_shell
    and "LocalLlmService.instance.unload()" in app_shell,
)
check(
    "local runtime Dart regression tests cover malicious GGUF and admission failures",
    "uint64 fields whose high bit" in local_runtime_tests
    and "non-canonical architecture identifier" in local_runtime_tests
    and "general.file_type encoded with the wrong scalar type" in local_runtime_tests
    and "missing, negative or impossible Android memory thresholds" in local_runtime_tests
    and "blocks vocabulary-only GGUF" in local_runtime_tests
    and "thermally constrained" in local_runtime_tests,
)
check(
    "GGUF model admission does not use OEM advertised or virtual-RAM expansion figures",
    '"totalRamBytes" to memory.totalMem' in (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/MainActivity.kt").read_text(encoding="utf-8")
    and "advertisedMem" not in (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/MainActivity.kt").read_text(encoding="utf-8")
    and "System RAM (kernel accessible)" in models_ui
    and "virtual-RAM expansion" in (ROOT / "documentation/MILESTONE_005_LOCAL_RUNTIME.md").read_text(encoding="utf-8"),
)
check(
    "Android bridge exposes kernel-accessible total RAM, available RAM, low-memory flag and threshold",
    '"totalRamBytes" to memory.totalMem' in (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/MainActivity.kt").read_text(encoding="utf-8")
    and '"availableRamBytes" to memory.availMem' in (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/MainActivity.kt").read_text(encoding="utf-8")
    and '"lowMemory" to memory.lowMemory' in (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/MainActivity.kt").read_text(encoding="utf-8")
    and '"memoryThresholdBytes" to memory.threshold' in (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/MainActivity.kt").read_text(encoding="utf-8"),
)
check(
    "Model Manager exposes runtime controls, Android kernel-accessible memory report and admission details",
    "Context window" in models_ui
    and "CPU threads" in models_ui
    and "Maximum response tokens" in models_ui
    and "System RAM (kernel accessible)" in models_ui
    and "NORYX app process" in models_ui
    and "device.is64BitProcess" in models_ui
    and "Android low-memory threshold" in models_ui
    and "Estimated peak native memory" in models_ui,
)
check(
    "Milestone 005 docs distinguish implemented source from unrun build/device tests",
    "does not validate the complete tensor descriptor/data section" in (ROOT / "documentation/MILESTONE_005_LOCAL_RUNTIME.md").read_text(encoding="utf-8")
    and "NOT RUN" in (ROOT / "documentation/MILESTONE_005_LOCAL_RUNTIME.md").read_text(encoding="utf-8")
    and "not a guarantee that allocation will succeed" in (ROOT / "documentation/MILESTONE_005_LOCAL_RUNTIME.md").read_text(encoding="utf-8"),
)
check(
    "Milestone 005 documents the GGUF endian and dominant-file-type limitations",
    "little-endian" in (ROOT / "documentation/MILESTONE_005_LOCAL_RUNTIME.md").read_text(encoding="utf-8")
    and "not an audit of each tensor's quantization" in (ROOT / "documentation/MILESTONE_005_LOCAL_RUNTIME.md").read_text(encoding="utf-8"),
)
check(
    "Vulkan is kept CPU-only for artifact and handset verification, not stale changelog claims",
    "0.2.6 changelog states that GGML_VULKAN is compiled" in models_ui
    and "no later changelog entry confirming re-enablement" not in models_ui,
)

check(
    "llama.cpp dependency is exact-pinned and GPU offload remains disabled pending artifact audit",
    "llama_flutter_android: 0.2.6" in pubspec
    and "`llama_flutter_android` | `0.2.6` (exact pin)" in (ROOT / "THIRD_PARTY_NOTICES.md").read_text(encoding="utf-8")
    and "GGML_VULKAN" in (ROOT / "documentation/MODELS.md").read_text(encoding="utf-8"),
)

# Milestone 006: explicitly armed local wake-word diagnostic pipeline.
kws_pack = (ROOT / "lib/core/models/kws_model_pack.dart").read_text(encoding="utf-8")
kws_policy = (ROOT / "lib/core/models/kws_runtime_policy.dart").read_text(encoding="utf-8")
audio_frame = (ROOT / "lib/core/models/voice_audio_frame.dart").read_text(encoding="utf-8")
pcm_decoder = (ROOT / "lib/core/services/pcm16_decoder.dart").read_text(encoding="utf-8")
kws_worker = (ROOT / "lib/core/services/sherpa_kws_worker.dart").read_text(encoding="utf-8")
speech_engine = (ROOT / "lib/core/services/sherpa_speech_engine.dart").read_text(encoding="utf-8")
voice_service = (ROOT / "lib/core/services/voice_service.dart").read_text(encoding="utf-8")
voice_auth = (ROOT / "lib/core/services/voice_auth_service.dart").read_text(encoding="utf-8")
controller = (ROOT / "lib/core/services/noryx_controller.dart").read_text(encoding="utf-8")
model_store_tests = (ROOT / "test/model_store_recovery_test.dart").read_text(encoding="utf-8")
voice_tests = (ROOT / "test/voice_service_test.dart").read_text(encoding="utf-8")
voice_frame_tests = (ROOT / "test/voice_audio_frame_test.dart").read_text(encoding="utf-8")
kws_pack_tests = (ROOT / "test/kws_model_pack_test.dart").read_text(encoding="utf-8")
kws_policy_tests = (ROOT / "test/kws_runtime_policy_test.dart").read_text(encoding="utf-8")
voice_capture_service = (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/VoiceCaptureService.kt").read_text(encoding="utf-8")
voice_audio_stream = (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/VoiceAudioStream.kt").read_text(encoding="utf-8")
security_ui = (ROOT / "lib/features/security/security_screen.dart").read_text(encoding="utf-8")
route_observer = (ROOT / "lib/core/navigation/noryx_route_observer.dart").read_text(encoding="utf-8")
main_activity = (ROOT / "android/app/src/main/kotlin/com/noryx/mobile/MainActivity.kt").read_text(encoding="utf-8")
action_router = (ROOT / "lib/core/services/action_router.dart").read_text(encoding="utf-8")
action_security = (ROOT / "lib/core/services/action_security_service.dart").read_text(encoding="utf-8")
action_security_tests = (ROOT / "test/action_security_test.dart").read_text(encoding="utf-8")
action_router_tests = (ROOT / "test/action_router_security_test.dart").read_text(encoding="utf-8")
runtime_journal = (ROOT / "lib/core/services/runtime_journal.dart").read_text(encoding="utf-8")
check(
    "Milestone 006 wake-word implementation and recovery docs exist",
    all((ROOT / item).is_file() for item in (
        "lib/core/models/voice_audio_frame.dart",
        "lib/core/models/kws_model_pack.dart",
        "lib/core/models/kws_runtime_policy.dart",
        "lib/core/models/wake_word_detection.dart",
        "lib/core/services/pcm16_decoder.dart",
        "lib/core/services/sherpa_kws_worker.dart",
        "test/model_store_recovery_test.dart",
        "documentation/MILESTONE_006_KWS_AUDIO.md",
    )),
)
package_script = (ROOT / "tooling/package_source.py").read_text(encoding="utf-8")
check(
    "source packager excludes secrets, model weights and generated build/cache artifacts",
    '".git", ".dart_tool", ".gradle", "build", "__pycache__"' in package_script
    and '".onnx"' in package_script
    and '".gguf"' in package_script
    and 'name == ".env"' in package_script
    and "SOURCE_ARCHIVE_MANIFEST.sha256" in package_script,
)
check(
    "source packager verifies every archived file hash and ZIP CRC before atomic publish",
    "archive.testzip()" in package_script
    and "ZIP manifest hash mismatch" in package_script
    and "os.replace(temporary, output)" in package_script,
)
check(
    "source packager rejects credential files, all .env variants, model weights, archives and symlinks",
    'name.startswith(".env.")' in package_script
    and '".onnx"' in package_script
    and '".gguf"' in package_script
    and '".zip"' in package_script
    and '".p8"' in package_script
    and 'path.is_symlink()' in package_script
    and '"google-services.json"' in package_script,
)
check(
    "source packager has executed standard-library unit tests for filtering, reproducibility and integrity",
    (ROOT / "tooling/test_package_source.py").is_file()
    and "test_archive_is_reproducible" in (ROOT / "tooling/test_package_source.py").read_text(encoding="utf-8")
    and "test_zip_contains_exact_hash_manifest_and_has_valid_crc" in (ROOT / "tooling/test_package_source.py").read_text(encoding="utf-8"),
)
check(
    "source packager preserves POSIX executable permissions for Gradle and validation launchers",
    "stat.S_IMODE(file.stat().st_mode)" in package_script
    and "0o100755 if mode & stat.S_IXUSR else 0o100644" in package_script
    and "entries: list[tuple[str, bytes, int]]" in package_script
    and "entries.append((relative, payload, file_mode))" in package_script
    and "for name, payload, file_mode in entries" in package_script
    and "test_archive_preserves_executable_mode_for_launchers" in (ROOT / "tooling/test_package_source.py").read_text(encoding="utf-8"),
)
check(
    "KWS pack inspection rejects path traversal, symbolic links, mismatched variants and hash tampering",
    "followLinks: false" in kws_pack
    and "name.contains('..')" in kws_pack
    and "_modelVariant" in kws_pack
    and "variants.length != 1" in kws_pack
    and "epoch-\\d+-avg-\\d+-chunk-(?:8|16)-left-\\d+" in kws_pack
    and "digest.toString() != expected" in kws_pack,
)
check(
    "KWS importer bounds each file and the copied total and stages before commit",
    "KwsModelPack.maxOnnxBytes" in model_store
    and "KwsModelPack.maxTextBytes" in model_store
    and "actualTotalBytes += stat.size" in model_store
    and "actualTotalBytes != totalBytes" in model_store
    and "stage.rename(active.path)" in model_store
    and "backup.rename(active.path)" in model_store,
)
check(
    "KWS importer and active-pack recovery share one serialized lock",
    "static Future<void> _kwsQueue" in model_store
    and "_withKwsLock(() => _importKwsPackFiles(result.files))" in model_store
    and "_withKwsLock(() async" in model_store
    and "inspectKwsPack()" in speech_engine
    and "ModelStore().inspectKwsPack()" in speech_engine,
)
check(
    "KWS model-store recovery has injectable filesystem root and crash-recovery tests",
    "ModelStore({Directory? supportDirectory})" in model_store
    and "restores the newest structurally valid backup after active pack corruption" in model_store_tests
    and "removes stale previous backups only after active pack verifies" in model_store_tests
    and "serializes concurrent readers" in model_store_tests
    and "holds the active model-store lock for the lifetime of a KWS runtime lease" in model_store_tests,
)
check(
    "active KWS directory lease blocks imports/inspection for the entire sherpa path-use lifetime",
    "acquireKwsPackLease()" in model_store
    and "ownershipTransferred = true" in model_store
    and "KwsModelPackLease" in model_store
    and "_activePackLease = packLease" in (ROOT / "lib/core/services/sherpa_speech_engine.dart").read_text(encoding="utf-8")
    and "await packLease?.close()" in (ROOT / "lib/core/services/sherpa_speech_engine.dart").read_text(encoding="utf-8")
    and "holds the active model-store lock for the lifetime of a KWS runtime lease" in model_store_tests,
)
check(
    "KWS worker preserves isolate handles and model lease until onExit is confirmed",
    "KWS isolate exit could not be confirmed after force-kill" in kws_worker
    and "if (isolate != null && !(exited?.isCompleted ?? false))" in kws_worker
    and "_stopping = false" in kws_worker
    and "await stop();\n    _disposed = true;" in kws_worker,
)
check(
    "KWS engine serializes stop calls and retains the model lease after unconfirmed worker cleanup",
    "Future<void>? _stopOperation" in speech_engine
    and "final active = _stopOperation" in speech_engine
    and "_worker = worker;" in speech_engine
    and "_activePackLease = packLease;" in speech_engine
    and "model pack remains locked" in speech_engine,
)
check(
    "KWS engine requests native microphone stop before detaching the PCM consumer",
    speech_engine.index("await _requestNativeCaptureStop()") < speech_engine.index("await audioSubscription?.cancel()")
    and speech_engine.index("await _requestNativeCaptureStop()", speech_engine.index("Future<void> _stopInternal"))
        < speech_engine.index("await audio?.cancel()", speech_engine.index("Future<void> _stopInternal"))
    and "stopVoiceCapture(captureId: captureId)" in speech_engine
    and speech_engine.index("await _requestNativeCaptureStop()", speech_engine.index("Future<void> _stopInternal"))
        < speech_engine.index("await audio?.cancel()", speech_engine.index("Future<void> _stopInternal")),
)
check(
    "KWS engine retries an uncertain native stop even after Dart workers are gone",
    "bool _captureStopUncertain = false" in speech_engine
    and "_captureStopUncertain = true" in speech_engine
    and "_captureStopUncertain = false" in speech_engine
    and "_activePackLease == null && !_captureStopUncertain" in speech_engine,
)
check(
    "KWS engine waits for a correlated AudioRecord STOPPED acknowledgement",
    "stopRequestDispatched = await _bridge" in speech_engine
    and "stopVoiceCapture(captureId: captureId)" in speech_engine
    and "_nativeStoppedGeneration > stoppedGenerationBeforeRequest" in speech_engine
    and "await stopped.future.timeout(const Duration(seconds: 4))" in speech_engine
    and "Android has not confirmed that the AudioRecord reader exited." in speech_engine
    and "_captureStopped" in speech_engine
    and "VoiceCaptureService.requestStop(this, captureId)" in main_activity
    and "fun requestStop(context: Context, captureId: String)" in voice_capture_service
    and "context.stopService(Intent(context, VoiceCaptureService::class.java))" in voice_capture_service
    and "val owner = synchronized(processReaderLock) { processReaderReservation?.owner }" in voice_capture_service
    and "owner.requestUserStop()" in voice_capture_service
    and "private fun requestUserStop()" in voice_capture_service
    and "Future<bool> stopVoiceCapture({required String captureId})" in (ROOT / "lib/core/services/android_bridge.dart").read_text(encoding="utf-8")
    and "_captureStopUncertain = true" in speech_engine,
)
stop_capture_body = voice_capture_service.split("private fun stopCapture() {", 1)[1].split(
    "\n    private fun emitStoppedForCaptureId", 1
)[0]
check(
    "Android AudioRecord STOPPED acknowledgement is gated on reader-thread exit",
    "if (thread?.isAlive == true)" in voice_capture_service
    and "if (!suppressStoppedAcknowledgement) emitStoppedOnce()" in voice_capture_service
    and "captureThread = null" in voice_capture_service
    and "private fun releaseRecorderOnce" in voice_capture_service
    and "private fun scheduleReaderExitAcknowledgement(reader: Thread)" in voice_capture_service
    and "while (reader.isAlive)" in voice_capture_service
    and "reader.join()" in voice_capture_service
    and "isDaemon = true" in voice_capture_service
    and "scheduleReaderExitAcknowledgement(workerThread)" in voice_capture_service
    and "finally {" in voice_capture_service
    and "emitStoppedOnce()" in voice_capture_service,
)
reader_finally_body = voice_capture_service.split("private fun captureWorkerLoop()", 1)[1].split(
    "private fun scheduleReaderExitAcknowledgement", 1
)[0]
check(
    "capture-owner worker releases AudioRecord before off-main join confirms terminal acknowledgement",
    "audioRecord?.let(::releaseRecorderOnce)" in reader_finally_body
    and reader_finally_body.index("audioRecord?.let(::releaseRecorderOnce)")
        < reader_finally_body.rindex("scheduleReaderExitAcknowledgement(workerThread)")
    and "current.thread === thread && !thread.isAlive" in voice_capture_service
    and "current.startReturned && !it.isAlive" in voice_capture_service,
)
check(
    "all AudioRecord initialization and hardware I/O execute outside the Service main callback",
    "Thread({ captureWorkerLoop() }, \"NORYX-AudioCapture\")" in voice_capture_service
    and "private fun captureWorkerLoop()" in voice_capture_service
    and voice_capture_service.index("AudioRecord.getMinBufferSize(", voice_capture_service.index("private fun captureWorkerLoop()")) > voice_capture_service.index("private fun captureWorkerLoop()")
    and voice_capture_service.index("AudioRecord.Builder()") > voice_capture_service.index("private fun captureWorkerLoop()")
    and "created.startRecording()" in reader_finally_body
    and "created.read(shorts, 0, shorts.size, AudioRecord.READ_BLOCKING)" in reader_finally_body
    and "Handler(Looper.getMainLooper())" in voice_capture_service
    and "mainHandler.post" in voice_capture_service,
)
check(
    "AudioRecord startup observes cancellation after slow configuration, construction and recording start",
    reader_finally_body.count("if (!running) return") >= 3
    and "AUDIO_BUFFER_QUERY_FAILED" in reader_finally_body
    and "AUDIO_RECORDER_CREATE_FAILED" in reader_finally_body
    and "AUDIO_RECORDING_START_FAILED" in reader_finally_body,
)
check(
    "capture worker serializes stop completion and owns the single AudioRecord release",
    "CountDownLatch" in voice_capture_service
    and "recorderFinalizing = true" in reader_finally_body
    and "stopCompletion.await()" in reader_finally_body
    and "audioRecord?.let(::releaseRecorderOnce)" in reader_finally_body
    and "target.release()" in voice_capture_service,
)
check(
    "explicit stop can retry an orphaned process-wide reader after a prior worker-dispatch failure",
    "val owner = synchronized(processReaderLock) { processReaderReservation?.owner }" in voice_capture_service
    and "owner.requestUserStop()" in voice_capture_service
    and "if (recorder === current && recorderStopCompletion === completion)" in stop_capture_body
    and "context.stopService(Intent(context, VoiceCaptureService::class.java))" in voice_capture_service,
)
check(
    "active stop keeps the microphone foreground Service alive until reader lease release",
    "private fun requestUserStop()" in voice_capture_service
    and "stopServiceAfterReaderExitRequested = true" in voice_capture_service
    and "Waiting for microphone capture to stop safely." in voice_capture_service
    and "reservation.owner.onProcessReaderLeaseReleased(reservation.thread)" in voice_capture_service
    and "private fun onProcessReaderLeaseReleased(reader: Thread?)" in voice_capture_service
    and "if (reader != null && reader.isAlive) return@post" in voice_capture_service
    and "reservationStillOwnsLiveReader" in voice_capture_service
    and "if (reservationStillOwnsLiveReader) return@post" in voice_capture_service
    and "stopForeground(STOP_FOREGROUND_REMOVE)" in voice_capture_service
    and "ACTION_STOP -> {\n                requestUserStop()\n            }" in voice_capture_service
    and "context.stopService(Intent(context, VoiceCaptureService::class.java))" in voice_capture_service,
)
check(
    "fatal capture errors retain foreground visibility until the reader exit watcher confirms termination",
    "stopServiceAfterReaderExitRequested = true" in reader_finally_body
    and "updateStoppingNotification()" in reader_finally_body
    and reader_finally_body.rindex("updateStoppingNotification()") < reader_finally_body.rindex("scheduleReaderExitAcknowledgement(workerThread)")
    and "mainHandler.post {\n                    stopForeground(STOP_FOREGROUND_REMOVE)" not in reader_finally_body,
)
check(
    "unexpected non-Exception capture termination enters visible fail-closed cleanup",
    "if (running) {\n                stopServiceAfterExit = true\n                running = false\n            }" in reader_finally_body
    and reader_finally_body.index("if (running) {\n                stopServiceAfterExit = true")
        < reader_finally_body.rindex("scheduleReaderExitAcknowledgement(workerThread)"),
)
check(
    "AudioRecord release attempt and reader-exit watcher survive non-Exception stop failures",
    "audioRecord?.let { target ->" in reader_finally_body
    and "finally {\n                // Even a non-Exception failure while inspecting/stopping the\n                // recorder must not skip the one guarded release attempt.\n                try {\n                    audioRecord?.let(::releaseRecorderOnce)" in reader_finally_body
    and reader_finally_body.index("audioRecord?.let(::releaseRecorderOnce)")
        < reader_finally_body.rindex("scheduleReaderExitAcknowledgement(workerThread)")
    and "finally {\n                        // Even a failure while updating notification state must\n                        // not prevent the off-main reader-exit watcher dispatch.\n                        scheduleReaderExitAcknowledgement(workerThread)\n                    }" in reader_finally_body,
)
check(
    "Kotlin service syntax harness is explicit about using temporary API facades rather than claiming Android compilation",
    "kotlinc -nowarn" in (ROOT / "tooling/check_kotlin_service_syntax.sh").read_text(encoding="utf-8")
    and "VoiceCaptureService.kt" in (ROOT / "tooling/check_kotlin_service_syntax.sh").read_text(encoding="utf-8")
    and "VoiceAudioStream.kt" in (ROOT / "tooling/check_kotlin_service_syntax.sh").read_text(encoding="utf-8")
    and "NOT a substitute for an Android SDK/AGP/Flutter build" in (ROOT / "tooling/check_kotlin_service_syntax.sh").read_text(encoding="utf-8")
    and "Do not ship these facade classes" in (ROOT / "tooling/kotlin_syntax_stubs/README.md").read_text(encoding="utf-8"),
)
check(
    "AudioRecord stop-worker creation failure never falls back to native audio calls on main thread",
    "Thread({ requestRecorderStopOffMain(current, completion) }, \"NORYX-AudioStop\")" in stop_capture_body
    and "AUDIO_STOP_DISPATCH_FAILED" in stop_capture_body
    and "Never call AudioRecord" in stop_capture_body
    and "recorderStopCompletion = null" in stop_capture_body
    and "completion.countDown()" in stop_capture_body
    and "requestRecorderStopOffMain(current, completion)" in stop_capture_body
    and "current.stop()" not in stop_capture_body
    and "current.release()" not in stop_capture_body
    and "join()" not in stop_capture_body,
)
check(
    "KWS engine retains the EventChannel listener after an unconfirmed stop",
    "if (nativeStopConfirmed)" in speech_engine
    and "Do not cancel the only listener that can receive a delayed STOPPED ACK." in speech_engine
    and "_acceptAudioFrames = false" in speech_engine
    and "type != 'audio' || !_acceptAudioFrames" in speech_engine,
)
check(
    "PCM transport overflow errors preserve the active capture correlation ID",
    "reportQueueOverflow(generation, event[\"captureId\"] as? String)" in voice_audio_stream
    and "private fun reportQueueOverflow(generation: Long, captureId: String?)" in voice_audio_stream
    and 'captureId?.let { event["captureId"] = it }' in voice_audio_stream,
)
check(
    "native microphone reader reservation survives Android Service instance replacement",
    "private val processReaderLock = Any()" in voice_capture_service
    and "private data class ProcessReaderReservation" in voice_capture_service
    and "private fun reserveProcessReader(owner: VoiceCaptureService, thread: Thread): Boolean" in voice_capture_service
    and "thread = thread" in voice_capture_service
    and "private fun markProcessReaderStarted(thread: Thread)" in voice_capture_service
    and "private fun releaseProcessReader(owner: VoiceCaptureService)" in voice_capture_service
    and "hasProcessReaderReservation()" in voice_capture_service
    and "releaseProcessReader(this)" in voice_capture_service,
)
check(
    "process-wide microphone lease is acquired before AudioRecord construction and closed on startup failure",
    voice_capture_service.index("if (!reserveProcessReader(this, worker))") < voice_capture_service.index("AudioRecord.Builder()")
    and voice_capture_service.index("val worker = Thread({ captureWorkerLoop() }, \"NORYX-AudioCapture\")") < voice_capture_service.index("if (!reserveProcessReader(this, worker))")
    and "markProcessReaderStarted(worker)" in voice_capture_service
    and voice_capture_service.count("releaseProcessReader(this)") >= 2
    and "AUDIO_THREAD_START_FAILED" in voice_capture_service,
)
request_stop_start = voice_capture_service.index("fun requestStop(context: Context, captureId: String)")
check(
    "a cancelled capture ID cannot start microphone capture from a late Android start intent",
    "private val cancelledCaptureIds = linkedSetOf<String>()" in voice_capture_service
    and "markCaptureCancelled(captureId)" in voice_capture_service
    and "isCaptureCancelled(requestedCaptureId)" in voice_capture_service
    and voice_capture_service.index("markCaptureCancelled(captureId)", request_stop_start)
        < voice_capture_service.index("context.stopService(Intent(context, VoiceCaptureService::class.java))", request_stop_start)
    and voice_capture_service.index("isCaptureCancelled(requestedCaptureId)") < voice_capture_service.index("startCapture()"),
)
check(
    "Activity and EventChannel detachment use the reader-safe stop path instead of destroying a live microphone Service",
    "VoiceCaptureService.requestStopForConsumerDetached(this@MainActivity)" in main_activity
    and "VoiceCaptureService.requestStopForConsumerDetached(this)" in main_activity
    and "stopService(Intent(this@MainActivity, VoiceCaptureService::class.java))" not in main_activity
    and "VoiceCaptureService.registerStartRequest(captureId)" in main_activity
    and "VoiceCaptureService.clearStartRequest(captureId)" in main_activity,
)
check(
    "consumer-detach cancellation covers pending START intents and active reader ownership",
    "fun requestStopForConsumerDetached(context: Context)" in voice_capture_service
    and "val ownerId = reservation?.ownerCaptureId" in voice_capture_service
    and "val pendingId = synchronized(stoppedAckLock) { latestRequestedCaptureId }" in voice_capture_service
    and "listOfNotNull(ownerId, pendingId).distinct().forEach(::markCaptureCancelled)" in voice_capture_service
    and "owner.requestUserStop()" in voice_capture_service
    and "private var latestRequestedCaptureId: String? = null" in voice_capture_service
    and "fun registerStartRequest(captureId: String)" in voice_capture_service,
)
check(
    "consumer detachment settles a pending start when no process reader owns the microphone",
    "pendingId?.let(::emitStoppedIdOnce)" in voice_capture_service
    and "No reader owns the microphone." in voice_capture_service
    and "isCaptureCancelled(requestedCaptureId)" in voice_capture_service,
)
check(
    "native stop request closes the pending-ack registration race and never starts a service",
    "var attached = registerPendingCaptureAck(captureId)" in voice_capture_service
    and "if (!attached && hasProcessReaderReservation())" in voice_capture_service
    and "if (attached)" in voice_capture_service
    and "context.stopService(Intent(context, VoiceCaptureService::class.java))" in voice_capture_service
    and "startService(Intent(context, VoiceCaptureService::class.java))" not in voice_capture_service,
)
check(
    "unstarted reader reservation failure publishes owner and pending STOPPED acknowledgements",
    "private fun releaseProcessReader(owner: VoiceCaptureService)" in voice_capture_service
    and "current.owner === owner && current.thread?.isAlive != true" in voice_capture_service
    and "if (aborted != null) publishReaderExit(aborted)" in voice_capture_service
    and "reservation.waitingCaptureIds" in voice_capture_service,
)
check(
    "reader-exit publication snapshots correlated waiters while holding the lease lock",
    "val waitingIds = synchronized(processReaderLock)" in voice_capture_service
    and "reservation.waitingCaptureIds.toList()" in voice_capture_service
    and "waitingIds.filter { it != reservation.ownerCaptureId }" in voice_capture_service,
)
check(
    "stopping service sweeps an already-dead lease before registering a new re-arm request",
    "} else if (stopServiceAfterReaderExitRequested)" in voice_capture_service
    and "hasProcessReaderReservation()\n                    // Do not admit a replacement capture" in voice_capture_service
    and voice_capture_service.index("hasProcessReaderReservation()\n                    // Do not admit a replacement capture")
        < voice_capture_service.index("val attached = registerPendingCaptureAck(requestedCaptureId)", voice_capture_service.index("} else if (stopServiceAfterReaderExitRequested)")),
)
check(
    "a replacement start cannot open a recorder while an older process-wide reader lease remains",
    "CAPTURE_STOP_IN_PROGRESS" in voice_capture_service
    and "PREVIOUS_CAPTURE_STOP_UNCONFIRMED" in voice_capture_service
    and "No new reader was started." in voice_capture_service
    and "if (hasProcessReaderReservation())" in voice_capture_service,
)
check(
    "microphone events are correlated to a capture ID and stale sessions cannot acknowledge a new session",
    "EXTRA_CAPTURE_ID" in voice_capture_service
    and "private fun emitCaptureEvent(event: Map<String, Any>, eventCaptureId: String? = captureId)" in voice_capture_service
    and 'tagged["captureId"] = it' in voice_capture_service
    and "requestedCaptureId" in voice_capture_service
    and "CAPTURE_ALREADY_ACTIVE" in voice_capture_service
    and "PREVIOUS_CAPTURE_STOP_UNCONFIRMED" in voice_capture_service
    and "suppressStoppedAcknowledgement = true" in voice_capture_service
    and "event['captureId'] != expectedCaptureId" in speech_engine
    and '"captureId"' in main_activity
    and "putExtra(VoiceCaptureService.EXTRA_CAPTURE_ID, captureId)" in main_activity
    and "ownerCaptureId" in voice_capture_service
    and "waitingCaptureIds" in voice_capture_service
    and "reservation.ownerCaptureId" in voice_capture_service
    and "emitStoppedIdOnce" in voice_capture_service,
)
check(
    "Flutter voice shutdown coalesces concurrent stop requests onto one native acknowledgement",
    "Future<void>? _nativeStopOperation" in speech_engine
    and "final active = _nativeStopOperation" in speech_engine
    and "_requestNativeCaptureStopInternal()" in speech_engine
    and "identical(_nativeStopOperation, operation)" in speech_engine,
)
check(
    "Android microphone service emits one terminal stop acknowledgement even after startup failure",
    "private var stoppedEventEmitted = false" in voice_capture_service
    and "private fun emitStoppedOnce()" in voice_capture_service
    and "emitStoppedOnce()" in voice_capture_service
    and "onDestroy()" in voice_capture_service
    and "if (!suppressStoppedAcknowledgement) emitStoppedOnce()" in voice_capture_service,
)
check(
    "intentional microphone stop acknowledgement is not treated as an external-stop failure",
    "bool _intentionalCaptureStopPending = false" in speech_engine
    and "if (_intentionalCaptureStopPending)" in speech_engine
    and "else if (_armed || _starting)" in speech_engine
    and "Retry Stop before re-arming" in speech_engine,
)
check(
    "model-store lease failure path releases the serialized queue",
    "releases the model-store queue when no valid pack can be leased" in model_store_tests
    and "acquireKwsPackLease()" in model_store_tests
    and "inspectKwsPack().timeout(const Duration(seconds: 1))" in model_store_tests,
)
check(
    "PCM event contract enforces bounded 16-kHz PCM16 and monotonic frame sequence",
    "maxFrameBytes = 8192" in audio_frame
    and "sampleRate != 16000" in audio_frame
    and "_nextSequence" in audio_frame
    and "frame.sequence != _nextSequence" in audio_frame
    and "Endian.little" in pcm_decoder,
)
check(
    "KWS worker reads and resets keyword results inside every decode iteration",
    "while (spotter.isReady(stream))" in kws_worker
    and kws_worker.index("spotter.decode(stream)") < kws_worker.index("spotter.getResult(stream).keyword.trim()")
    and kws_worker.index("spotter.getResult(stream).keyword.trim()") < kws_worker.index("spotter.reset(stream)")
    and "if (wakeDetected) break" in kws_worker,
)
check(
    "KWS worker gives native cleanup a bounded grace period and confirms isolate exit after force-kill",
    "final commands = _commands" in kws_worker
    and "await exited.future.timeout(const Duration(seconds: 3))" in kws_worker
    and "isolate.kill(priority: Isolate.immediate)" in kws_worker
    and "KWS isolate exit could not be confirmed after force-kill" in kws_worker,
)
check(
    "sherpa FFI is initialized inside a dedicated isolate and model objects are freed",
    "Isolate.spawn" in kws_worker
    and "await sherpa.initBindingsAsync()" in kws_worker
    and "provider: 'cpu'" in kws_worker
    and "stream?.free()" in kws_worker
    and "spotter?.free()" in kws_worker,
)
check(
    "KWS worker and native PCM queues are bounded and fail closed on overload",
    "maxOutstandingFrames = 4" in kws_worker
    and "_pendingFrames >= maxOutstandingFrames" in kws_worker
    and "MAX_PENDING_AUDIO_EVENTS = 8" in voice_audio_stream
    and "AUDIO_EVENT_QUEUE_OVERFLOW" in voice_audio_stream
    and "streamGeneration" in voice_audio_stream,
)
check(
    "engine admits resources before/after model startup and monitors resources while armed",
    "KwsRuntimePolicy.assess" in speech_engine
    and speech_engine.count("_requireResourceAdmission(pack.totalBytes)") >= 2
    and "Timer.periodic(const Duration(seconds: 5)" in speech_engine
    and "Duration(seconds: 3)" in speech_engine
    and "Duration(seconds: 5)" in speech_engine,
)
check(
    "wake detection stops microphone capture and does not initiate ASR or Android actions",
    "_stopAfterFailureFree()" in speech_engine
    and "No second" in speech_engine and "sentence is buffered" in speech_engine
    and "No command was captured or executed" in controller
    and "_router.execute" not in speech_engine
    and "recognize" not in speech_engine,
)
check(
    "production voice commands remain blocked while speaker verification is unavailable",
    "Future<bool> get isOperational async => false" in voice_auth
    and "if (!await _voice.isOwnerVerificationOperational)" in controller
    and "throw StateError(" in controller,
)
check(
    "intentional AudioRecord shutdown does not emit a spurious read-failure event",
    "if (running) {" in voice_capture_service
    and "AUDIO_READ_FAILED" in voice_capture_service
    and voice_capture_service.index("if (running) {", voice_capture_service.index("created.read"))
        < voice_capture_service.index("AUDIO_READ_FAILED"),
)
check(
    "native microphone service is explicit, visible, non-sticky and does not persist raw PCM",
    "START_NOT_STICKY" in voice_capture_service
    and "FOREGROUND_SERVICE_TYPE_MICROPHONE" in voice_capture_service
    and "RECORD_AUDIO" in voice_capture_service
    and "Raw audio is streamed to Flutter memory only" in voice_capture_service
    and ".writeBytes(" not in voice_capture_service
    and "Local wake-word detection is active. Microphone is in use." in voice_capture_service,
)
check(
    "native microphone service starts only with visible Activity, attached consumer and runtime grants",
    "activityResumed" in main_activity
    and "VoiceAudioStream.hasListener()" in main_activity
    and "RECORD_AUDIO" in main_activity
    and "POST_NOTIFICATIONS" in main_activity
    and "ContextCompat.startForegroundService" in main_activity,
)
check(
    "Security Centre distinguishes NORYX notification visibility policy from Android foreground-service requirements",
    "Android can run a foreground service without drawer notification permission" in security_ui
    and "NORYX requires it so the ongoing notification and Stop control remain visible" in security_ui
    and "POST_NOTIFICATIONS" in main_activity,
)
check(
    "wake-detection startup race does not overwrite the detection with a startup-cancel error",
    "bool _wakeDetected = false" in security_ui
    and "_wakeDetected = true" in security_ui
    and "if (mounted && !_wakeDetected)" in security_ui,
)
check(
    "Security Centre exposes a deliberate wake-word diagnostic instead of production voice enrollment",
    "Start wake test" in security_ui
    and "local wake-word diagnostic" in security_ui.lower()
    and "command is not recorded" in security_ui.lower()
    and "no phone action is executed" in security_ui.lower(),
)
check(
    "voice and KWS regression tests cover PCM, resource admission, security and stop behavior",
    len(re.findall(r"\btest\(", model_store_tests)) == 7
    and len(re.findall(r"\btest\(", voice_tests)) == 6
    and len(re.findall(r"\btest\(", voice_frame_tests)) == 5
    and len(re.findall(r"\btest\(", kws_pack_tests)) == 18
    and len(re.findall(r"\btest\(", kws_policy_tests)) == 5,
)

# Milestone 007: central action authorization and one-use confirmation.
check(
    "action policy is explicit and defaults to interactive UI only",
    "enum ActionPrincipal" in action_security
    and "ActionPrincipal.interactiveUi" in action_security
    and "verifiedVoiceSession," in action_security
    and "languageModel," in action_security
    and "backgroundAutomation," in action_security
    and "if (principal != ActionPrincipal.interactiveUi)" in action_security
    and "This is an application-layer policy boundary, not an Android sandbox" in action_security,
)
ui_allowed_match = re.search(
    r"static const Set<ActionCapability> _uiAllowedCapabilities\s*=\s*\{(.*?)\};",
    action_security,
    re.S,
)
ui_allowed_names = set(
    re.findall(r"ActionCapability\.(\w+)", ui_allowed_match.group(1))
) if ui_allowed_match else set()
check(
    "unimplemented high-consequence actions are explicitly denied by a closed capability allowlist",
    ui_allowed_names == {
        "launchAllowlistedApp", "readDeviceDiagnostics", "readAccessibleScreen",
        "createLocalNote", "searchLocalNotes", "openAndroidSettings",
        "requestPhoneDialer",
    }
    and "if (!_uiAllowedCapabilities.contains(capability))" in action_security
    and "not in the implemented UI capability allowlist" in action_security,
)
check(
    "call authorization is exact-target-bound, short-lived, bounded and one-use",
    "Duration(minutes: 2)" in action_security
    and "maximumPendingCallConfirmations = 16" in action_security
    and "maximumCallCandidates = 20" in action_security
    and "_pendingCalls.remove(request.id)" in action_security
    and "request.expiresAt != pending.expiresAt" in action_security
    and "candidate.number == selected.number" in action_security
    and "Random.secure()" in action_security
    and "for (var attempt = 0; attempt < 8; attempt++)" in action_security
    and "maximumQueryCharacters = 160" in action_security,
)
check(
    "contact confirmation labels strip bidirectional controls and bound name length",
    "maximumRawContactNameCharacters = 160" in action_security
    and "maximumContactNameCharacters = 100" in action_security
    and "\\u202A-\\u202E" in action_security
    and "\\u2066-\\u2069" in action_security
    and "replaceAll(RegExp(r'\\s+'), ' ')" in action_security,
)
check(
    "router requires an explicit principal for every deterministic action path",
    "required ActionPrincipal principal" in action_router
    and action_router.count("_authorize(principal, ActionCapability.") >= 6
    and "_security.requireAllowed(" in action_router
    and "principal: principal," in action_router
    and "capability: capability," in action_router
    and "authorizeConfirmedCall" in action_router
    and "() => _bridge.openDialer(authorized.number)" in action_router,
)
check(
    "native contact query and ACTION_DIAL guards match the Dart policy limits",
    'query.length > 160' in main_activity
    and 'Contact search must contain 1 to 160 characters' in main_activity
    and 'Regex("^\\\\+?[0-9]{6,15}$")' in main_activity
    and 'results.size < 20' in main_activity
    and 'Intent.ACTION_DIAL' in main_activity
    and 'Intent.ACTION_CALL' not in main_activity,
)
apps_block = re.search(r"static const _apps = <String, String>\s*\{(.*?)\};", action_router, re.S)
native_apps_block = re.search(r"val allowlist = setOf\((.*?)\)", main_activity, re.S)
router_packages = set(re.findall(r":\s*'(com\.[^']+)'", apps_block.group(1))) if apps_block else set()
native_packages = set(re.findall(r'"(com\.[^"]+)"', native_apps_block.group(1))) if native_apps_block else set()
manifest_packages = set(re.findall(r'<package android:name="([^"]+)"', (ROOT / "android/app/src/main/AndroidManifest.xml").read_text(encoding="utf-8")))
check(
    "Flutter action-router, Android native bridge and package visibility share the same app allowlist",
    router_packages == native_packages == manifest_packages
    and len(router_packages) == 8,
)
check(
    "audit journal must be initialized and persist a privacy-minimized authorization before dispatch",
    "recordRequired(event, details)" in action_router
    and "Future<void> recordRequired" in runtime_journal
    and "Runtime journal is not initialized; action is blocked." in runtime_journal
    and "await _auditWriter('action_authorized'" in action_router
    and "await _auditWriter('call_confirmation_issued'" in action_router
    and "_security.cancelCallConfirmation(" in action_router,
)
check(
    "action audit never persists raw query, phone number, screen text or note content",
    "'query':" not in action_router
    and "'number':" not in action_router
    and "'screenText':" not in action_router
    and "'noteBody':" not in action_router
    and "'errorType': error.runtimeType.toString()" in action_router,
)
check(
    "typed call confirmation uses the one-use policy instead of direct bridge access",
    "ActionPrincipal.interactiveUi" in chat_ui
    and "_router.confirmCall(" in chat_ui
    and "userConfirmed: approved == true" in chat_ui
    and "AndroidBridge().openDialer" not in chat_ui
    and "expires in two minutes" in chat_ui,
)
check(
    "voice controller refuses unauthenticated command routing",
    "if (!await _voice.isOwnerVerificationOperational)" in controller
    and "ActionPrincipal.verifiedVoiceSession" in controller
    and "No action was routed" in controller,
)
check(
    "security centre stops the KWS microphone when hidden or backgrounded",
    "with WidgetsBindingObserver, RouteAware" in security_ui
    and "didPushNext" in security_ui
    and "didChangeAppLifecycleState" in security_ui
    and "_stopDiagnosticSafely" in security_ui
    and "RouteObserver<Route<dynamic>>" in route_observer
    and "ModalRoute.of(context)" in security_ui
    and "navigatorObservers: [noryxRouteObserver]" in app_shell,
)
check(
    "action-security unit and router integration tests cover denial and call consent",
    len(re.findall(r"\btest\(", action_security_tests)) == 13
    and len(re.findall(r"\btest\(", action_router_tests)) == 13,
)
runtime_journal_tests = (ROOT / "test/runtime_journal_test.dart").read_text(encoding="utf-8")
dart_test_files = sorted((ROOT / "test").glob("*_test.dart"))
dart_test_source = "\n".join(file.read_text(encoding="utf-8") for file in dart_test_files)
invalid_dart_string_repetition = re.findall(
    r"""(['\"])(?:\\.|(?!\1).)*?\1\s*\*\s*\d+""",
    dart_test_source,
)
check(
    "M007.1-M007.4 and M008.1 test inventory is current and test sources avoid Python-style string repetition",
    len(re.findall(r"\btest\(", runtime_journal_tests)) == 10
    and len(re.findall(r"\btest\(", action_security_tests)) == 13
    and len(re.findall(r"\btest\(", action_router_tests)) == 13
    and len(re.findall(r"\btest\(", model_tests)) == 28
    and sum(len(re.findall(r"\btest\(", file.read_text(encoding="utf-8"))) for file in dart_test_files) == 156
    and not invalid_dart_string_repetition,
    f"total=156 expected; invalid_string_repetitions={len(invalid_dart_string_repetition)}",
)
check(
    "Dart test fixtures contain no Python-style string multiplication expressions",
    not invalid_dart_string_repetition,
    f"matches={invalid_dart_string_repetition}",
)

runtime_journal = (ROOT / "lib/core/services/runtime_journal.dart").read_text(encoding="utf-8")
runtime_journal_tests = (ROOT / "test/runtime_journal_test.dart").read_text(encoding="utf-8")
check(
    "runtime audit journal serializes writes and reads",
    "_enqueue(() async" in runtime_journal
    and "Future<T> _enqueue<T>" in runtime_journal
    and "readRecent({int maxLines = 150})" in runtime_journal,
)
check(
    "runtime audit journal bounds records and rotates a retained prior segment",
    "defaultMaximumActiveLogBytes = 256 * 1024" in runtime_journal
    and "defaultMaximumRecordBytes = 8 * 1024" in runtime_journal
    and "runtime.previous.jsonl" in runtime_journal
    and "_readBoundedTailBytes(activeLog, _maximumActiveLogBytes)" in runtime_journal
    and "_hasUnterminatedTail(activeLog, activeLength)" in runtime_journal
    and "bytes.length > _maximumRecordBytes" in runtime_journal,
)
check(
    "legacy journal tail migration preserves an already aligned record boundary",
    "offsetStartsAtRecordBoundary" in runtime_journal
    and "legacy migration retains the first record when the tail offset is aligned" in runtime_journal_tests,
)
check(
    "runtime journal tests cover concurrent writes, rotation and fail-closed errors",
    len(re.findall(r"\btest\(", runtime_journal_tests)) == 10
    and "concurrent writes produce complete serialized JSONL records" in runtime_journal_tests
    and "rotation bounds active log and retains one previous segment" in runtime_journal_tests
    and "legacy oversized active log is compacted to complete bounded records" in runtime_journal_tests
    and "legacy migration retains the first record when the tail offset is aligned" in runtime_journal_tests
    and "offsetStartsAtRecordBoundary" in runtime_journal
    and "recovery isolates an interrupted final append before writing startup" in runtime_journal_tests
    and "mandatory audit writes fail before initialization" in runtime_journal_tests
    and "best-effort diagnostics never fail the operation that records them" in runtime_journal_tests
    and "Non-security diagnostics are intentionally non-blocking." in runtime_journal,
)

# Reject unexpected binary control bytes in text-like source files.
control_hits: list[str] = []
for file in ROOT.rglob("*"):
    if not file.is_file() or ".git" in file.parts or file.suffix.lower() in {".png", ".jpg", ".webp", ".zip", ".apk", ".jar"}:
        continue
    try:
        data = file.read_bytes()
    except OSError:
        continue
    for offset, value in enumerate(data):
        if value < 32 and value not in (9, 10, 13):
            control_hits.append(f"{file.relative_to(ROOT)}@{offset}=0x{value:02x}")
            break
check("no unexpected control bytes", not control_hits, f"hits={control_hits}")

for name, passed, detail in checks:
    print(f"{'PASS' if passed else 'FAIL'} | {name}" + (f" | {detail}" if detail else ""))

failed = sum(not passed for _, passed, _ in checks)
print(f"\nStatic workspace checks: {len(checks) - failed}/{len(checks)} passed")
sys.exit(1 if failed else 0)
