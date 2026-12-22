package com.noryx.mobile

import android.Manifest
import android.app.ActivityManager
import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.os.PowerManager
import android.os.StatFs
import android.provider.ContactsContract
import android.provider.Settings
import android.view.WindowManager
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.EventChannel
import com.noryx.mobile.actions.AndroidActionRouter
import com.noryx.mobile.actions.NoryxActionBridge
import com.noryx.mobile.actions.NoryxActionBridgeHooks
import com.noryx.mobile.cloud.GmailRestClient
import com.noryx.mobile.cloud.NoryxGeminiBridge
import com.noryx.mobile.cloud.NoryxGmailAuthRegistry
import com.noryx.mobile.cloud.NoryxGmailBridge
import com.noryx.mobile.database.LocalWorkspaceDatabase
import com.noryx.mobile.database.NoryxLocalDataBridge
import com.noryx.mobile.reminders.ReminderScheduler as WorkspaceReminderScheduler
import com.noryx.mobile.resource.GgufHeaderValidator
import com.noryx.mobile.resource.ModelLeaseRegistry
import com.noryx.mobile.resource.NoryxModelManagerBridge
import com.noryx.mobile.resource.NoryxModelManagerHooks
import com.noryx.mobile.speaker.NoryxSpeakerBridge
import com.noryx.mobile.voice.NoryxVoiceBridge
import com.noryx.mobile.voice.Pcm16AudioPlayback
import com.noryx.mobile.voice.SynthesizedSpeech
import java.util.concurrent.Executors

class MainActivity : FlutterFragmentActivity() {
    private val channelName = "com.noryx.mobile/native"
    private val voiceAudioChannelName = "com.noryx.mobile/voice_audio"
    private val wakeEventsChannelName = "com.noryx.mobile/wake_events"
    private val wakeChannelId = "noryx_wake_overlay"
    private val wakeNotificationId = 6401
    private val actionWakeOverlay = "com.noryx.mobile.ACTION_WAKE_OVERLAY"
    @Volatile private var activityResumed = false
    @Volatile private var wakeEventSink: EventChannel.EventSink? = null
    @Volatile private var pendingWakeLabel: String? = null
    private val pcmPlayback = Pcm16AudioPlayback()
    private val ttsExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "NORYX-TtsPlayback").apply { isDaemon = true }
    }

    private val allowedLaunchPackages = setOf(
        "com.whatsapp", "com.google.android.youtube", "com.android.chrome", "com.google.android.gm",
        "com.google.android.apps.maps", "com.google.android.apps.photos", "com.google.android.dialer",
        "com.google.android.apps.messaging"
    )

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        registerIntegratedBridges(flutterEngine)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, voiceAudioChannelName).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                VoiceAudioStream.attach(events)
            }

            override fun onCancel(arguments: Any?) {
                VoiceAudioStream.attach(null)
                // Never leave the microphone running without an attached consumer.
                // Keep its foreground notification visible until AudioRecord's
                // actual reader has exited; the service owns terminal cleanup.
                VoiceCaptureService.requestStopForConsumerDetached(this@MainActivity)
            }
        })
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, wakeEventsChannelName).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                wakeEventSink = events
                pendingWakeLabel?.let { label ->
                    pendingWakeLabel = null
                    events?.success(mapOf("type" to "wake_overlay", "label" to label))
                }
            }

            override fun onCancel(arguments: Any?) {
                wakeEventSink = null
            }
        })
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "getDeviceInfo" -> result.success(getDeviceInfo())
                    "startVoiceCapture" -> startVoiceCapture(call, result)
                    "stopVoiceCapture" -> stopVoiceCapture(call, result)
                    "playPcm" -> playPcm(call, result)
                    "stopPcm" -> {
                        pcmPlayback.close()
                        result.success(null)
                    }
                    "triggerWakeOverlay" -> {
                        val label = call.argument<String>("label") ?: "Hey NORYX"
                        triggerWakeOverlay(label)
                        result.success(null)
                    }
                    "dismissWakeOverlay" -> {
                        dismissWakeOverlay()
                        result.success(null)
                    }
                    "openBatterySettings" -> {
                        startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                        result.success(null)
                    }
                    "openAssistantSettings" -> {
                        startActivity(Intent(Settings.ACTION_VOICE_INPUT_SETTINGS))
                        result.success(null)
                    }
                    "openFullScreenIntentSettings" -> {
                        if (Build.VERSION.SDK_INT >= 34) {
                            startActivity(
                                Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT)
                                    .setData(Uri.parse("package:$packageName"))
                            )
                        } else {
                            startActivity(
                                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                    .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                            )
                        }
                        result.success(null)
                    }
                    "launchApp" -> launchApp(call, result)
                    "resolveContacts" -> resolveContacts(call, result)
                    "openDialer" -> openDialer(call, result)
                    "openSettings" -> openSettings(call, result)
                    "openAccessibilitySettings" -> {
                        startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                        result.success(null)
                    }
                    "readScreenText" -> {
                        val text = NoryxAccessibilityService.instance?.readVisibleText()
                        if (text == null) result.error("ACCESSIBILITY_DISABLED", "Enable NORYX Accessibility in Android Settings.", null)
                        else result.success(text)
                    }
                    "performAccessibilityAction" -> performAccessibilityAction(call, result)
                    "scheduleReminder" -> scheduleReminder(call, result)
                    "cancelReminder" -> cancelReminder(call, result)
                    "reschedulePendingReminders" -> {
                        ReminderScheduler.reschedulePending(this, afterBoot = false)
                        result.success(null)
                    }
                    "getReminderTerminalStates" -> result.success(ReminderScheduler.terminalStates(this))
                    "acknowledgeReminderTerminalStates" -> acknowledgeReminderTerminalStates(call, result)
                    else -> result.notImplemented()
                }
            } catch (security: SecurityException) {
                result.error("PERMISSION_DENIED", security.message, null)
            } catch (error: Exception) {
                result.error("NORYX_NATIVE_ERROR", error.message ?: error.javaClass.simpleName, null)
            }
        }
    }

    private fun getDeviceInfo(): Map<String, Any?> {
        val activityManager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val memory = ActivityManager.MemoryInfo()
        activityManager.getMemoryInfo(memory)
        val stat = StatFs(Environment.getDataDirectory().absolutePath)
        val batteryManager = getSystemService(Context.BATTERY_SERVICE) as BatteryManager
        val rawBattery = batteryManager.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
        val battery = if (rawBattery in 0..100) rawBattery else -1
        val thermal = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val power = getSystemService(Context.POWER_SERVICE) as PowerManager
            when (power.currentThermalStatus) {
                PowerManager.THERMAL_STATUS_NONE -> "none"
                PowerManager.THERMAL_STATUS_LIGHT -> "light"
                PowerManager.THERMAL_STATUS_MODERATE -> "moderate"
                PowerManager.THERMAL_STATUS_SEVERE -> "severe"
                PowerManager.THERMAL_STATUS_CRITICAL -> "critical"
                PowerManager.THERMAL_STATUS_EMERGENCY -> "emergency"
                PowerManager.THERMAL_STATUS_SHUTDOWN -> "shutdown"
                else -> "unknown"
            }
        } else null
        val glEsVersion = activityManager.deviceConfigurationInfo.glEsVersion
        val vulkanLevel = packageManager.systemAvailableFeatures
            .firstOrNull { it.name == PackageManager.FEATURE_VULKAN_HARDWARE_LEVEL }
            ?.version
        val vulkanCompute = packageManager.hasSystemFeature(PackageManager.FEATURE_VULKAN_HARDWARE_COMPUTE)
        return mapOf(
            "model" to Build.MODEL,
            "manufacturer" to Build.MANUFACTURER,
            "androidVersion" to Build.VERSION.RELEASE,
            "socModel" to (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) Build.SOC_MODEL else Build.HARDWARE),
            "cpuCores" to Runtime.getRuntime().availableProcessors(),
            "apiLevel" to Build.VERSION.SDK_INT,
            "supportedAbis" to Build.SUPPORTED_ABIS.toList(),
            "totalRamBytes" to memory.totalMem,
            "availableRamBytes" to memory.availMem,
            "lowMemory" to memory.lowMemory,
            "memoryThresholdBytes" to memory.threshold,
            "is64BitProcess" to android.os.Process.is64Bit(),
            "freeStorageBytes" to stat.availableBytes,
            "batteryPercent" to battery,
            "thermalStatus" to thermal,
            "glEsVersion" to glEsVersion,
            "vulkanHardwareLevel" to vulkanLevel,
            "vulkanCompute" to vulkanCompute
        )
    }

    private fun launchApp(call: MethodCall, result: MethodChannel.Result) {
        val packageName = call.argument<String>("packageName") ?: throw IllegalArgumentException("packageName missing")
        val allowlist = setOf(
            "com.whatsapp", "com.google.android.youtube", "com.android.chrome", "com.google.android.gm",
            "com.google.android.apps.maps", "com.google.android.apps.photos", "com.google.android.dialer",
            "com.google.android.apps.messaging"
        )
        if (packageName !in allowlist) throw SecurityException("App is not in the NORYX launch allowlist")
        val intent = packageManager.getLaunchIntentForPackage(packageName)
            ?: throw IllegalStateException("The requested app is not installed or is not launchable")
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivity(intent)
        result.success(null)
    }

    private fun resolveContacts(call: MethodCall, result: MethodChannel.Result) {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) {
            throw SecurityException("Grant Contacts permission in NORYX Permission Centre first")
        }
        val query = call.argument<String>("query")?.trim().orEmpty()
        if (query.isEmpty() || query.length > 160) {
            throw IllegalArgumentException("Contact search must contain 1 to 160 characters")
        }
        val results = mutableListOf<Map<String, String>>()
        val projection = arrayOf(
            ContactsContract.CommonDataKinds.Phone.CONTACT_ID,
            ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
            ContactsContract.CommonDataKinds.Phone.NUMBER
        )
        contentResolver.query(
            ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
            projection,
            "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME} LIKE ?",
            arrayOf("%$query%"),
            "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME} ASC"
        )?.use { cursor ->
            val idIndex = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.CONTACT_ID)
            val nameIndex = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME)
            val numberIndex = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.NUMBER)
            while (cursor.moveToNext() && results.size < 20) {
                results.add(mapOf(
                    "id" to cursor.getString(idIndex).orEmpty(),
                    "name" to cursor.getString(nameIndex).orEmpty(),
                    "number" to cursor.getString(numberIndex).orEmpty()
                ))
            }
        }
        result.success(results)
    }

    private fun openDialer(call: MethodCall, result: MethodChannel.Result) {
        val number = call.argument<String>("number")?.trim().orEmpty()
        if (!Regex("^\\+?[0-9]{6,15}$").matches(number)) throw IllegalArgumentException("Invalid telephone number")
        startActivity(Intent(Intent.ACTION_DIAL, Uri.parse("tel:$number")))
        result.success(null)
    }

    private fun openSettings(call: MethodCall, result: MethodChannel.Result) {
        val section = call.argument<String>("section") ?: "general"
        val intent = when (section) {
            "wifi" -> Intent(Settings.ACTION_WIFI_SETTINGS)
            "bluetooth" -> Intent(Settings.ACTION_BLUETOOTH_SETTINGS)
            "notifications" -> Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
            "app_permissions" -> Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
            else -> Intent(Settings.ACTION_SETTINGS)
        }
        startActivity(intent)
        result.success(null)
    }

    private fun performAccessibilityAction(call: MethodCall, result: MethodChannel.Result) {
        val service = NoryxAccessibilityService.instance
        if (service == null) {
            result.error("ACCESSIBILITY_DISABLED", "Enable NORYX Accessibility in Android Settings.", null)
            return
        }
        val action = call.argument<String>("action") ?: ""
        val target = call.argument<String>("targetText")
        result.success(service.performNoryxAction(action, target))
    }

    private fun scheduleReminder(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id") ?: throw IllegalArgumentException("id missing")
        val title = call.argument<String>("title") ?: "NORYX reminder"
        val body = call.argument<String>("body") ?: "You have a reminder."
        val fireAt = call.argument<Number>("fireAt")?.toLong()
            ?: throw IllegalArgumentException("fireAt missing")
        ReminderScheduler.schedule(this, id, title, body, fireAt)
        result.success(null)
    }

    private fun cancelReminder(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id") ?: throw IllegalArgumentException("id missing")
        ReminderScheduler.cancel(this, id)
        result.success(null)
    }

    private fun acknowledgeReminderTerminalStates(call: MethodCall, result: MethodChannel.Result) {
        val ids = call.argument<List<String>>("ids") ?: emptyList()
        if (ids.size > ReminderRules.MAX_TERMINAL) {
            throw IllegalArgumentException("Too many reminder state acknowledgements.")
        }
        ReminderScheduler.acknowledgeTerminalStates(this, ids)
        result.success(null)
    }

    override fun onResume() {
        super.onResume()
        activityResumed = true
        // Reconcile any alarm registrations missed by an interrupted boot broadcast.
        try {
            ReminderScheduler.reschedulePending(this, afterBoot = false)
        } catch (_: Exception) {
            // Keep app startup available; the durable reminder ledger is retained for retry.
        }
    }

    override fun onPause() {
        activityResumed = false
        super.onPause()
    }

    override fun onDestroy() {
        pcmPlayback.close()
        ttsExecutor.shutdownNow()
        // Engine detachment normally invokes EventChannel.onCancel. This explicit
        // stop also covers Activity destruction before the stream cancellation.
        VoiceCaptureService.requestStopForConsumerDetached(this)
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == actionWakeOverlay) {
            val label = intent.getStringExtra("wake_label") ?: "Hey NORYX"
            applyLockScreenWakeFlags(true)
            emitWakeOverlay(label)
        }
    }

    private fun playPcm(call: MethodCall, result: MethodChannel.Result) {
        val raw = call.argument<List<*>>("samples") ?: return result.success(null)
        val rate = call.argument<Number>("sampleRate")?.toInt() ?: 22050
        if (raw.isEmpty()) return result.success(null)
        val floats = FloatArray(raw.size) { i -> ((raw[i] as? Number)?.toFloat() ?: 0f).coerceIn(-1f, 1f) }
        ttsExecutor.execute {
            try {
                pcmPlayback.play(SynthesizedSpeech(floats, rate))
                runOnUiThread { result.success(null) }
            } catch (e: Exception) {
                runOnUiThread { result.error("TTS_PLAY_FAILED", e.message ?: e.javaClass.simpleName, null) }
            }
        }
    }

    private fun applyLockScreenWakeFlags(enabled: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(enabled)
            setTurnScreenOn(enabled)
        } else {
            @Suppress("DEPRECATION")
            if (enabled) {
                window.addFlags(
                    WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                        WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
                )
            } else {
                window.clearFlags(
                    WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                        WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
                )
            }
        }
        if (enabled) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    private fun emitWakeOverlay(label: String) {
        val sink = wakeEventSink
        if (sink != null) {
            runOnUiThread { sink.success(mapOf("type" to "wake_overlay", "label" to label)) }
        } else {
            pendingWakeLabel = label
        }
    }

    private fun triggerWakeOverlay(label: String) {
        runOnUiThread { applyLockScreenWakeFlags(true) }
        emitWakeOverlay(label)
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                wakeChannelId,
                "NORYX Wake Overlay",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Shows the NORYX holographic entity when Hey NORYX is detected"
                setSound(null, null)
                enableVibration(true)
            }
            manager.createNotificationChannel(channel)
        }
        val wakeIntent = Intent(this, MainActivity::class.java).apply {
            action = actionWakeOverlay
            putExtra("wake_label", label)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val pi = PendingIntent.getActivity(
            this,
            6402,
            wakeIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val notification = NotificationCompat.Builder(this, wakeChannelId)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle("NORYX awake")
            .setContentText(label)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setAutoCancel(true)
            .setFullScreenIntent(pi, true)
            .setContentIntent(pi)
            .build()
        manager.notify(wakeNotificationId, notification)
        if (!activityResumed) {
            runCatching { startActivity(wakeIntent) }
        }
    }

    private fun dismissWakeOverlay() {
        runOnUiThread { applyLockScreenWakeFlags(false) }
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.cancel(wakeNotificationId)
    }

    private fun stopVoiceCapture(call: MethodCall, result: MethodChannel.Result) {
        val captureId = call.argument<String>("captureId")?.trim().orEmpty()
        if (!Regex("^[a-zA-Z0-9_-]{8,96}$").matches(captureId)) {
            result.error("CAPTURE_ID_INVALID", "Voice capture stop requires the active session identifier.", null)
            return
        }
        try {
            // Attach the request ID to the actual process-wide reader before
            // stopping the Service. No new background Service is started.
            VoiceCaptureService.requestStop(this, captureId)
            result.success(true)
        } catch (security: SecurityException) {
            result.error("VOICE_STOP_SECURITY_BLOCK", security.message, null)
        } catch (error: Exception) {
            result.error("VOICE_STOP_REQUEST_FAILED", error.message, null)
        }
    }

    private fun startVoiceCapture(call: MethodCall, result: MethodChannel.Result) {
        if (!activityResumed) {
            result.error("ACTIVITY_NOT_VISIBLE", "Open NORYX before arming the microphone.", null)
            return
        }
        if (!VoiceAudioStream.hasListener()) {
            result.error("AUDIO_CONSUMER_NOT_ATTACHED", "The local wake-word processor must be ready before microphone capture starts.", null)
            return
        }
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            result.error("MIC_PERMISSION_REQUIRED", "Grant microphone permission in NORYX Permission Centre first.", null)
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            result.error("NOTIFICATION_PERMISSION_REQUIRED", "NORYX requires notification permission for a drawer-visible armed-service status and Stop control.", null)
            return
        }
        val captureId = call.argument<String>("captureId")?.trim().orEmpty()
        if (!Regex("^[a-zA-Z0-9_-]{8,96}$").matches(captureId)) {
            result.error("CAPTURE_ID_INVALID", "Voice capture session identifier is missing or malformed.", null)
            return
        }
        try {
            val intent = Intent(this, VoiceCaptureService::class.java)
                .setAction(VoiceCaptureService.ACTION_START)
                .putExtra(VoiceCaptureService.EXTRA_CAPTURE_ID, captureId)
            VoiceCaptureService.registerStartRequest(captureId)
            ContextCompat.startForegroundService(this, intent)
            result.success(null)
        } catch (security: SecurityException) {
            VoiceCaptureService.clearStartRequest(captureId)
            result.error("VOICE_SERVICE_SECURITY_BLOCK", security.message, null)
        } catch (error: Exception) {
            VoiceCaptureService.clearStartRequest(captureId)
            result.error("VOICE_SERVICE_START_FAILED", error.message, null)
        }
    }

    private fun registerIntegratedBridges(flutterEngine: FlutterEngine) {
        NoryxModelManagerHooks.ggufImportValidator = GgufHeaderValidator
        NoryxModelManagerHooks.removalGuard = ModelLeaseRegistry
        NoryxActionBridgeHooks.routerFactory = { ctx ->
            val workspaceDb = LocalWorkspaceDatabase(ctx)
            val gmailClient = NoryxGmailAuthRegistry.provider?.let { GmailRestClient(it) }
            AndroidActionRouter(
                context = ctx,
                database = workspaceDb,
                reminderScheduler = WorkspaceReminderScheduler(ctx, workspaceDb),
                allowedPackages = allowedLaunchPackages,
                gmailClient = gmailClient,
            )
        }

        val plugins = flutterEngine.plugins
        if (!plugins.has(NoryxSpeakerBridge::class.java)) plugins.add(NoryxSpeakerBridge())
        if (!plugins.has(NoryxVoiceBridge::class.java)) plugins.add(NoryxVoiceBridge())
        if (!plugins.has(NoryxModelManagerBridge::class.java)) plugins.add(NoryxModelManagerBridge())
        if (!plugins.has(NoryxLocalDataBridge::class.java)) plugins.add(NoryxLocalDataBridge())
        if (!plugins.has(NoryxGeminiBridge::class.java)) plugins.add(NoryxGeminiBridge())
        if (!plugins.has(NoryxGmailBridge::class.java)) plugins.add(NoryxGmailBridge())
        if (!plugins.has(NoryxActionBridge::class.java)) plugins.add(NoryxActionBridge())
    }
}
