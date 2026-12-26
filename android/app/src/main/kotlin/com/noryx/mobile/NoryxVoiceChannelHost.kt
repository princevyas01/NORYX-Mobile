package com.noryx.mobile

import android.Manifest
import android.app.Activity
import android.app.ActivityManager
import android.app.AlarmManager
import android.app.KeyguardManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.SearchManager
import android.app.role.RoleManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.os.SystemClock
import android.provider.ContactsContract
import android.provider.MediaStore
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Log
import android.view.KeyEvent
import android.view.WindowManager
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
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
import com.noryx.mobile.voice.Pcm16AudioPlayback
import com.noryx.mobile.voice.SynthesizedSpeech
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Engine-scoped host for all NORYX MethodChannels, EventChannels, integrated bridges,
 * offline TTS playback, and overlay/wake coordination. Lives as long as [NoryxEngineHolder]
 * so background voice turns survive [MainActivity] teardown and Recents swipes.
 */
class NoryxVoiceChannelHost private constructor(context: Context) {
    private val appContext = context.applicationContext
    private val packageName = appContext.packageName
    private val mainHandler = Handler(Looper.getMainLooper())

    private val channelName = "com.noryx.mobile/native"
    private val voiceAudioChannelName = "com.noryx.mobile/voice_audio"
    private val wakeEventsChannelName = "com.noryx.mobile/wake_events"
    private val wakeChannelId = "noryx_wake_overlay"
    private val wakeNotificationId = 6401
    private val actionWakeOverlay = "com.noryx.mobile.ACTION_WAKE_OVERLAY"

    @Volatile private var attachedEngine: FlutterEngine? = null
    @Volatile private var currentActivityRef: WeakReference<Activity>? = null
    @Volatile var activityResumed: Boolean = false
        private set

    @Volatile private var wakeEventSink: EventChannel.EventSink? = null
    @Volatile private var pendingWakeLabel: String? = null
    @Volatile private var pendingAssistantTrigger: String? = null
    @Volatile private var lastWakeEmitLabel: String = ""
    @Volatile private var lastWakeEmitMs: Long = 0L

    private val pcmPlayback = Pcm16AudioPlayback()
    private val ttsExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "NORYX-TtsPlayback").apply { isDaemon = true }
    }
    private val ioExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "NORYX-FileHash").apply { isDaemon = true }
    }

    @Volatile private var offlineTts: TextToSpeech? = null
    @Volatile private var offlineTtsReady = false
    private val offlineTtsLock = Any()
    private val pendingTtsDone = mutableMapOf<String, () -> Unit>()

    private val allowedLaunchPackages = setOf(
        "com.whatsapp", "com.google.android.youtube", "com.android.chrome", "com.google.android.gm",
        "com.google.android.apps.maps", "com.google.android.apps.photos", "com.google.android.dialer",
        "com.google.android.apps.messaging", "com.vibeflow.music_player"
    )

    companion object {
        private const val TAG = "NORYX-VOICE"
        private const val WAKE_DEDUP_WINDOW_MS = 400L

        @Volatile private var instance: NoryxVoiceChannelHost? = null

        fun get(context: Context): NoryxVoiceChannelHost {
            instance?.let { return it }
            return synchronized(this) {
                instance ?: NoryxVoiceChannelHost(context.applicationContext).also { instance = it }
            }
        }
    }

    init {
        WakeOverlayController.get(appContext).onCancel = { emitOverlayCancel() }
    }

    fun attachActivity(activity: Activity) {
        currentActivityRef = WeakReference(activity)
    }

    fun detachActivity(activity: Activity) {
        if (currentActivityRef?.get() === activity) {
            currentActivityRef = null
            activityResumed = false
            VoiceCaptureService.lastActivityResumed = false
        }
    }

    fun setActivityResumed(activity: Activity, resumed: Boolean) {
        if (resumed) {
            currentActivityRef = WeakReference(activity)
            activityResumed = true
            VoiceCaptureService.lastActivityResumed = true
        } else if (currentActivityRef?.get() === activity) {
            activityResumed = false
            VoiceCaptureService.lastActivityResumed = false
        }
    }

    fun attachEngine(flutterEngine: FlutterEngine) {
        if (attachedEngine === flutterEngine) return
        attachedEngine = flutterEngine
        registerIntegratedBridges(flutterEngine)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, voiceAudioChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    VoiceAudioStream.attach(events)
                }

                override fun onCancel(arguments: Any?) {
                    VoiceAudioStream.attach(null)
                    // Phase 3: Do NOT stop VoiceCaptureService while the cached engine lives.
                    // Capture stops only on explicit user Stop or actual engine teardown.
                    Log.i(TAG, "voice_audio onCancel (engine alive, service kept)")
                }
            })

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, wakeEventsChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    wakeEventSink = events
                    pendingWakeLabel?.let { label ->
                        pendingWakeLabel = null
                        events?.success(
                            mapOf(
                                "type" to "wake_overlay",
                                "label" to label,
                                "inForeground" to activityResumed,
                            )
                        )
                    }
                    pendingAssistantTrigger?.let { source ->
                        pendingAssistantTrigger = null
                        events?.success(
                            mapOf(
                                "type" to "assistant_trigger",
                                "source" to source,
                            )
                        )
                    }
                }

                override fun onCancel(arguments: Any?) {
                    wakeEventSink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                try {
                    handleMethodCall(call, result)
                } catch (security: SecurityException) {
                    result.error("PERMISSION_DENIED", security.message, null)
                } catch (error: Exception) {
                    result.error("NORYX_NATIVE_ERROR", error.message ?: error.javaClass.simpleName, null)
                }
            }
    }

    private fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getDeviceInfo" -> result.success(getDeviceInfo())
            "sha256File" -> sha256File(call, result)
            "logVoiceDiag" -> {
                val raw = call.argument<String>("msg").orEmpty()
                val sanitized = raw.replace('\r', ' ').replace('\n', ' ').take(400)
                Log.i(TAG, "[DART] $sanitized")
                result.success(null)
            }
            "getVoiceDiagCounters" -> result.success(VoiceCaptureService.getDiagCounters(activityResumed))
            "getBundledModelsStatus" -> result.success(BundledModelInstaller.get(appContext).getStatus())
            "installBundledModels" -> result.success(BundledModelInstaller.get(appContext).startInstallIfNeeded(appContext.filesDir))
            "startVoiceCapture" -> startVoiceCapture(call, result)
            "stopVoiceCapture" -> stopVoiceCapture(call, result)
            "playPcm" -> playPcm(call, result)
            "playPcm16" -> playPcm16(call, result)
            "stopPcm" -> {
                pcmPlayback.close()
                runCatching { offlineTts?.stop() }
                result.success(null)
            }
            "speakOfflineSystemTts" -> speakOfflineSystemTts(call, result)
            "stopOfflineSystemTts" -> {
                runCatching { offlineTts?.stop() }
                result.success(null)
            }
            "hasCallPhonePermission" -> result.success(
                ContextCompat.checkSelfPermission(appContext, Manifest.permission.CALL_PHONE) == PackageManager.PERMISSION_GRANTED
            )
            "placeDirectCall" -> placeDirectCall(call, result)
            "setTorch" -> setTorch(call, result)
            "playMusic" -> playMusic(call, result)
            "triggerWakeOverlay" -> {
                val label = call.argument<String>("label") ?: "Hey Jarvis"
                triggerWakeOverlay(label)
                result.success(null)
            }
            "dismissWakeOverlay" -> {
                dismissWakeOverlay()
                result.success(null)
            }
            "cancelWakeNotification" -> {
                val manager = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                manager.cancel(wakeNotificationId)
                result.success(null)
            }
            "updateOverlayState" -> {
                val state = call.argument<String>("state")?.trim().orEmpty().ifEmpty { "listening" }
                val text = call.argument<String>("text").orEmpty()
                val autoHideMs = call.argument<Number>("autoHideMs")?.toLong()
                VoiceCaptureService.showOrUpdateOverlay(appContext, state, text, autoHideMs)
                result.success(null)
            }
            "hideWakeOverlay" -> {
                VoiceCaptureService.hideOverlay(appContext)
                val manager = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                manager.cancel(wakeNotificationId)
                result.success(null)
            }
            "isDeviceLocked" -> result.success(isDeviceLocked())
            "isDefaultAssistant" -> result.success(isDefaultAssistant())
            "setArmedPref" -> {
                val armed = call.argument<Boolean>("armed") == true
                VoiceCaptureService.setArmedPref(appContext, armed)
                result.success(null)
            }
            "getArmedPref" -> result.success(VoiceCaptureService.getArmedPref(appContext))
            "showRearmNotification" -> {
                val reason = call.argument<String>("reason").orEmpty()
                VoiceCaptureService.showRearmNotification(appContext, reason)
                result.success(null)
            }
            "getBackgroundReadiness" -> result.success(getBackgroundReadiness())
            "updateVoiceNotification" -> {
                val title = call.argument<String>("title")?.trim().orEmpty().ifEmpty { "NORYX is armed" }
                val text = call.argument<String>("text")?.trim().orEmpty()
                VoiceCaptureService.updateArmedStatusNotification(appContext, title, text)
                result.success(null)
            }
            "openBatterySettings" -> {
                val power = appContext.getSystemService(Context.POWER_SERVICE) as PowerManager
                val alreadyIgnoring = Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
                    runCatching { power.isIgnoringBatteryOptimizations(packageName) }.getOrDefault(false)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && !alreadyIgnoring) {
                    runCatching {
                        startActivityCompat(
                            Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                                .setData(Uri.parse("package:$packageName"))
                        )
                    }.onFailure {
                        startActivityCompat(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                    }
                } else {
                    startActivityCompat(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                }
                result.success(null)
            }
            "openExactAlarmSettings" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    runCatching {
                        startActivityCompat(
                            Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM)
                                .setData(Uri.parse("package:$packageName"))
                        )
                    }.onFailure {
                        startActivityCompat(
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                                .setData(Uri.parse("package:$packageName"))
                        )
                    }
                } else {
                    startActivityCompat(
                        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                            .setData(Uri.parse("package:$packageName"))
                    )
                }
                result.success(null)
            }
            "openAssistantSettings" -> {
                openAssistantSettings()
                result.success(null)
            }
            "openFullScreenIntentSettings" -> {
                if (Build.VERSION.SDK_INT >= 34) {
                    startActivityCompat(
                        Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT)
                            .setData(Uri.parse("package:$packageName"))
                    )
                } else {
                    startActivityCompat(
                        Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                    )
                }
                result.success(null)
            }
            "openOverlaySettings" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    runCatching {
                        startActivityCompat(
                            Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION)
                                .setData(Uri.parse("package:$packageName"))
                        )
                    }.onFailure {
                        startActivityCompat(
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                                .setData(Uri.parse("package:$packageName"))
                        )
                    }
                }
                result.success(null)
            }
            "launchApp" -> launchApp(call, result)
            "launchAppByName" -> launchAppByName(call, result)
            "resolveContacts" -> resolveContacts(call, result)
            "openDialer" -> openDialer(call, result)
            "openSettings" -> openSettings(call, result)
            "openAccessibilitySettings" -> {
                startActivityCompat(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                result.success(null)
            }
            "readScreenText" -> {
                val text = NoryxAccessibilityService.instance?.readVisibleText()
                if (text == null) result.error("ACCESSIBILITY_DISABLED", "Enable NORYX Accessibility in Android Settings.", null)
                else result.success(text)
            }
            "getScreenTree" -> {
                val tree = NoryxAccessibilityService.instance?.getScreenTree()
                if (tree == null) result.error("ACCESSIBILITY_DISABLED", "Enable NORYX Accessibility in Android Settings.", null)
                else result.success(tree)
            }
            "performUiAction" -> performUiAction(call, result)
            "deviceControl" -> deviceControl(call, result)
            "performAccessibilityAction" -> performAccessibilityAction(call, result)
            "scheduleReminder" -> scheduleReminder(call, result)
            "cancelReminder" -> cancelReminder(call, result)
            "reschedulePendingReminders" -> {
                ReminderScheduler.reschedulePending(appContext, afterBoot = false)
                result.success(null)
            }
            "getReminderTerminalStates" -> result.success(ReminderScheduler.terminalStates(appContext))
            "acknowledgeReminderTerminalStates" -> acknowledgeReminderTerminalStates(call, result)
            else -> result.notImplemented()
        }
    }

    private fun startActivityCompat(intent: Intent) {
        val activity = currentActivityRef?.get()
        if (activity != null && !activity.isFinishing && !activity.isDestroyed) {
            activity.startActivity(intent)
        } else {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            appContext.startActivity(intent)
        }
    }

    private fun isDeviceLocked(): Boolean {
        val keyguard = appContext.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        val power = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
        return (keyguard?.isKeyguardLocked == true) || (power?.isInteractive != true)
    }

    private fun isDefaultAssistant(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val roleManager = appContext.getSystemService(Context.ROLE_SERVICE) as? RoleManager
            if (roleManager != null && roleManager.isRoleAvailable(RoleManager.ROLE_ASSISTANT)) {
                return runCatching { roleManager.isRoleHeld(RoleManager.ROLE_ASSISTANT) }.getOrDefault(false)
            }
        }
        val secureAssistant = runCatching {
            Settings.Secure.getString(appContext.contentResolver, "assistant")
        }.getOrNull().orEmpty()
        return secureAssistant.contains(packageName)
    }

    private fun openAssistantSettings() {
        val candidates = listOf(
            Intent(Settings.ACTION_VOICE_INPUT_SETTINGS),
            Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS),
            Intent(Settings.ACTION_SETTINGS),
        )
        for (intent in candidates) {
            if (runCatching { startActivityCompat(intent) }.isSuccess) return
        }
    }

    fun getBackgroundReadiness(): Map<String, Boolean> {
        val manager = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val canFullScreen = Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE ||
            runCatching { manager.canUseFullScreenIntent() }.getOrDefault(false)
        val power = appContext.getSystemService(Context.POWER_SERVICE) as PowerManager
        val ignoringBattery = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            runCatching { power.isIgnoringBatteryOptimizations(packageName) }.getOrDefault(false)
        } else true
        val canExactAlarms = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val alarms = appContext.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            runCatching { alarms.canScheduleExactAlarms() }.getOrDefault(false)
        } else true
        val accessibilityOn = NoryxAccessibilityService.instance != null
        val canDrawOverlays = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            runCatching { Settings.canDrawOverlays(appContext) }.getOrDefault(false)
        } else true
        return mapOf(
            "canUseFullScreenIntent" to canFullScreen,
            "ignoringBatteryOptimizations" to ignoringBattery,
            "canScheduleExactAlarms" to canExactAlarms,
            "accessibilityEnabled" to accessibilityOn,
            "canDrawOverlays" to canDrawOverlays,
            "isDefaultAssistant" to isDefaultAssistant(),
        )
    }

    fun emitWakeOverlay(label: String) {
        val now = SystemClock.elapsedRealtime()
        if (label == lastWakeEmitLabel && (now - lastWakeEmitMs) < WAKE_DEDUP_WINDOW_MS) {
            Log.i(TAG, "emitWakeOverlay deduplicated")
            return
        }
        lastWakeEmitLabel = label
        lastWakeEmitMs = now

        val sink = wakeEventSink
        if (sink != null) {
            mainHandler.post {
                sink.success(
                    mapOf(
                        "type" to "wake_overlay",
                        "label" to label,
                        "inForeground" to activityResumed,
                    )
                )
            }
        } else {
            pendingWakeLabel = label
        }
    }

    fun emitOverlayCancel() {
        val sink = wakeEventSink ?: return
        mainHandler.post {
            sink.success(mapOf("type" to "overlay_cancel"))
        }
    }

    fun emitAssistantTrigger(source: String) {
        Log.i(TAG, "emitAssistantTrigger source=$source sinkReady=${wakeEventSink != null}")
        val sink = wakeEventSink
        if (sink != null) {
            mainHandler.post {
                sink.success(
                    mapOf(
                        "type" to "assistant_trigger",
                        "source" to source,
                    )
                )
            }
        } else {
            pendingAssistantTrigger = source
        }
    }

    fun applyLockScreenWakeFlags(enabled: Boolean) {
        val activity = currentActivityRef?.get() ?: return
        activity.runOnUiThread {
            if (activity.isFinishing || activity.isDestroyed) return@runOnUiThread
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                activity.setShowWhenLocked(enabled)
                activity.setTurnScreenOn(enabled)
            } else {
                @Suppress("DEPRECATION")
                if (enabled) {
                    activity.window.addFlags(
                        WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                            WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
                    )
                } else {
                    activity.window.clearFlags(
                        WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                            WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
                    )
                }
            }
            if (enabled) {
                activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            } else {
                activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            }
        }
    }

    private fun wakeScreenBriefly(durationMs: Long) {
        val powerManager = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
        if (!powerManager.isInteractive) {
            runCatching {
                @Suppress("DEPRECATION")
                val screenWake = powerManager.newWakeLock(
                    PowerManager.SCREEN_BRIGHT_WAKE_LOCK or
                        PowerManager.ACQUIRE_CAUSES_WAKEUP or
                        PowerManager.ON_AFTER_RELEASE,
                    "noryx:WakeOverlayScreen",
                )
                screenWake.setReferenceCounted(false)
                screenWake.acquire(durationMs)
            }
        }
    }

    fun triggerWakeOverlay(label: String) {
        val manager = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val canFullScreen = Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE ||
            runCatching { manager.canUseFullScreenIntent() }.getOrDefault(false)
        val canOverlay = Build.VERSION.SDK_INT < Build.VERSION_CODES.M ||
            runCatching { Settings.canDrawOverlays(appContext) }.getOrDefault(false)
        val locked = isDeviceLocked()
        val isInteractive = (appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager)?.isInteractive == true
        Log.i(
            TAG,
            "triggerWakeOverlay enter activityResumed=$activityResumed locked=$locked isInteractive=$isInteractive canOverlay=$canOverlay canFullScreen=$canFullScreen"
        )

        // Phase 2: Unlocked & in background -> compact overlay pill ONLY (no Activity hijack!).
        if (!activityResumed && !locked) {
            VoiceCaptureService.updateArmedStatusNotification(appContext, "NORYX listening", label)
            val overlayShown = VoiceCaptureService.showOrUpdateOverlay(appContext, "listening", label, null)
            if (!overlayShown) {
                postWakeHeadsUpNotification(manager, label, useFullScreenIntent = false)
            }
            Log.i(TAG, "triggerWakeOverlay unlockedBg overlayShown=$overlayShown startActivity=false")
            return
        }

        // Foreground on app -> in-app wake event & flags.
        if (activityResumed) {
            applyLockScreenWakeFlags(true)
            emitWakeOverlay(label)
            return
        }

        // Locked / screen-off -> notification + full-screen intent path (NO Keyguard bypass).
        val isInteractiveBefore = (appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager)?.isInteractive == true
        applyLockScreenWakeFlags(true)
        wakeScreenBriefly(4_000L)
        emitWakeOverlay(label)
        val wakeIntent = postWakeHeadsUpNotification(manager, label, useFullScreenIntent = true)
        Log.i(TAG, "triggerWakeOverlay notifPosted id=$wakeNotificationId canFullScreen=$canFullScreen")
        VoiceCaptureService.updateArmedStatusNotification(appContext, "NORYX listening", label)
        if (canFullScreen || canOverlay || isInteractiveBefore) {
            val res = runCatching { startActivityCompat(wakeIntent) }
            Log.i(
                TAG,
                "triggerWakeOverlay startActivity attempted=true ok=${res.isSuccess} err=${res.exceptionOrNull()?.javaClass?.simpleName} canOverlay=$canOverlay canFullScreen=$canFullScreen isInteractiveBefore=$isInteractiveBefore"
            )
        } else {
            Log.i(
                TAG,
                "triggerWakeOverlay startActivity attempted=false canOverlay=$canOverlay canFullScreen=$canFullScreen isInteractiveBefore=$isInteractiveBefore"
            )
        }
    }

    private fun postWakeHeadsUpNotification(
        manager: NotificationManager,
        label: String,
        useFullScreenIntent: Boolean,
    ): Intent {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                wakeChannelId,
                "NORYX Wake Overlay",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Shows the NORYX wake prompt when Hey Jarvis is detected"
                setSound(null, null)
                enableVibration(true)
            }
            manager.createNotificationChannel(channel)
        }
        val wakeIntent = Intent(appContext, MainActivity::class.java).apply {
            action = actionWakeOverlay
            putExtra("wake_label", label)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val pi = PendingIntent.getActivity(
            appContext,
            6402,
            wakeIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val builder = NotificationCompat.Builder(appContext, wakeChannelId)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle("NORYX awake")
            .setContentText(label)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setTimeoutAfter(12_000L)
            .setContentIntent(pi)
        if (useFullScreenIntent) {
            builder.setFullScreenIntent(pi, true)
        }
        manager.notify(wakeNotificationId, builder.build())
        return wakeIntent
    }

    fun dismissWakeOverlay() {
        pendingWakeLabel = null
        applyLockScreenWakeFlags(false)
        VoiceCaptureService.hideOverlay(appContext)
        val manager = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.cancel(wakeNotificationId)
    }

    private fun stopVoiceCapture(call: MethodCall, result: MethodChannel.Result) {
        val captureId = call.argument<String>("captureId")?.trim().orEmpty()
        if (!Regex("^[a-zA-Z0-9_-]{8,96}$").matches(captureId)) {
            result.error("CAPTURE_ID_INVALID", "Voice capture stop requires the active session identifier.", null)
            return
        }
        try {
            VoiceCaptureService.requestStop(appContext, captureId)
            result.success(true)
        } catch (security: SecurityException) {
            result.error("VOICE_STOP_SECURITY_BLOCK", security.message, null)
        } catch (error: Exception) {
            result.error("VOICE_STOP_REQUEST_FAILED", error.message, null)
        }
    }

    private fun startVoiceCapture(call: MethodCall, result: MethodChannel.Result) {
        val visExempt = NoryxVoiceInteractionService.isBound
        if (!activityResumed && !visExempt) {
            Log.i(TAG, "startVoiceCapture rejected: ACTIVITY_NOT_VISIBLE visBound=false")
            result.error("ACTIVITY_NOT_VISIBLE", "Open NORYX before arming the microphone.", null)
            return
        }
        if (!VoiceAudioStream.hasListener()) {
            result.error("AUDIO_CONSUMER_NOT_ATTACHED", "The local wake-word processor must be ready before microphone capture starts.", null)
            return
        }
        if (ContextCompat.checkSelfPermission(appContext, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            result.error("MIC_PERMISSION_REQUIRED", "Grant microphone permission in NORYX Permission Centre first.", null)
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(appContext, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            result.error("NOTIFICATION_PERMISSION_REQUIRED", "NORYX requires notification permission for a drawer-visible armed-service status and Stop control.", null)
            return
        }
        val captureId = call.argument<String>("captureId")?.trim().orEmpty()
        if (!Regex("^[a-zA-Z0-9_-]{8,96}$").matches(captureId)) {
            result.error("CAPTURE_ID_INVALID", "Voice capture session identifier is missing or malformed.", null)
            return
        }
        try {
            val intent = Intent(appContext, VoiceCaptureService::class.java)
                .setAction(VoiceCaptureService.ACTION_START)
                .putExtra(VoiceCaptureService.EXTRA_CAPTURE_ID, captureId)
            VoiceCaptureService.registerStartRequest(captureId)
            ContextCompat.startForegroundService(appContext, intent)
            Log.i(TAG, "startVoiceCapture dispatched activityResumed=$activityResumed visBound=$visExempt")
            result.success(null)
        } catch (security: SecurityException) {
            VoiceCaptureService.clearStartRequest(captureId)
            result.error("VOICE_SERVICE_SECURITY_BLOCK", security.message, null)
        } catch (error: Exception) {
            VoiceCaptureService.clearStartRequest(captureId)
            result.error("VOICE_SERVICE_START_FAILED", error.message, null)
        }
    }

    private fun sha256File(call: MethodCall, result: MethodChannel.Result) {
        val rawPath = call.argument<String>("path")?.trim()
        if (rawPath.isNullOrEmpty()) {
            result.error("INVALID_PATH", "File path is required.", null)
            return
        }
        ioExecutor.execute {
            try {
                val target = java.io.File(rawPath).canonicalFile
                val allowedRoots = listOfNotNull(
                    appContext.filesDir?.canonicalFile,
                    appContext.noBackupFilesDir?.canonicalFile,
                    appContext.cacheDir?.canonicalFile,
                )
                val withinPrivateStorage = allowedRoots.any { root ->
                    target.path == root.path || target.path.startsWith(root.path + java.io.File.separator)
                }
                if (!withinPrivateStorage || !target.isFile) {
                    mainHandler.post {
                        result.error("FORBIDDEN_PATH", "Only files inside NORYX app storage may be hashed.", null)
                    }
                    return@execute
                }
                val digest = java.security.MessageDigest.getInstance("SHA-256")
                val buffer = ByteArray(1024 * 1024)
                java.io.FileInputStream(target).use { input ->
                    while (true) {
                        val read = input.read(buffer)
                        if (read <= 0) break
                        digest.update(buffer, 0, read)
                    }
                }
                val hex = digest.digest().joinToString("") { "%02x".format(it) }
                mainHandler.post { result.success(hex) }
            } catch (error: Exception) {
                mainHandler.post {
                    result.error("HASH_FAILED", error.message ?: "Unable to compute SHA-256.", null)
                }
            }
        }
    }

    private fun getDeviceInfo(): Map<String, Any?> {
        val activityManager = appContext.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val memory = ActivityManager.MemoryInfo()
        activityManager.getMemoryInfo(memory)
        val stat = StatFs(Environment.getDataDirectory().absolutePath)
        val batteryManager = appContext.getSystemService(Context.BATTERY_SERVICE) as BatteryManager
        val rawBattery = batteryManager.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
        val battery = if (rawBattery in 0..100) rawBattery else -1
        val thermal = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val power = appContext.getSystemService(Context.POWER_SERVICE) as PowerManager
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
        val vulkanLevel = appContext.packageManager.systemAvailableFeatures
            .firstOrNull { it.name == PackageManager.FEATURE_VULKAN_HARDWARE_LEVEL }
            ?.version
        val vulkanCompute = appContext.packageManager.hasSystemFeature(PackageManager.FEATURE_VULKAN_HARDWARE_COMPUTE)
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
        val targetPackage = call.argument<String>("packageName") ?: throw IllegalArgumentException("packageName missing")
        if (targetPackage !in allowedLaunchPackages) throw SecurityException("App is not in the NORYX launch allowlist")
        val intent = appContext.packageManager.getLaunchIntentForPackage(targetPackage)
            ?: throw IllegalStateException("The requested app is not installed or is not launchable")
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivityCompat(intent)
        result.success(null)
    }

    private fun launchAppByName(call: MethodCall, result: MethodChannel.Result) {
        val rawQuery = call.argument<String>("query")?.trim()?.lowercase(Locale.ROOT) ?: ""
        val cleanQuery = rawQuery.replace(Regex("[^a-z0-9 ]"), " ").replace(Regex("\\s+"), " ").trim()
        val compactQuery = cleanQuery.replace(" ", "")
        if (cleanQuery.isEmpty() || compactQuery.length < 2) {
            result.success(null)
            return
        }
        val pm = appContext.packageManager
        val launcherIntent = Intent(Intent.ACTION_MAIN, null).apply {
            addCategory(Intent.CATEGORY_LAUNCHER)
        }
        val activities = pm.queryIntentActivities(launcherIntent, 0)
        var bestPkg: String? = null
        var bestLabel: String? = null
        var bestScore = Int.MAX_VALUE

        for (info in activities) {
            val pkg = info.activityInfo.packageName
            if (pkg == packageName) continue
            val labelRaw = (info.loadLabel(pm) as CharSequence?)?.toString()?.trim().orEmpty()
            val label = labelRaw.lowercase(Locale.ROOT).replace(Regex("[^a-z0-9 ]"), " ").replace(Regex("\\s+"), " ").trim()
            val compactLabel = label.replace(" ", "")
            if (label.isEmpty()) continue

            val score = when {
                label == cleanQuery || compactLabel == compactQuery -> 0
                label.startsWith(cleanQuery) || compactLabel.startsWith(compactQuery) -> 1
                label.split(" ").any { it == cleanQuery } -> 2
                label.contains(cleanQuery) || compactLabel.contains(compactQuery) -> 3
                cleanQuery.length >= 4 && levenshtein(compactQuery, compactLabel) <= 2 -> 4 + levenshtein(compactQuery, compactLabel)
                cleanQuery.length >= 4 && label.split(" ").any { it.length >= 4 && levenshtein(compactQuery, it) <= 1 } -> 5
                else -> Int.MAX_VALUE
            }
            if (score < bestScore) {
                bestScore = score
                bestPkg = pkg
                bestLabel = labelRaw
                if (score == 0) break
            }
        }

        if (bestPkg == null) {
            result.success(null)
            return
        }
        val launchIntent = pm.getLaunchIntentForPackage(bestPkg)
        if (launchIntent == null) {
            result.success(null)
            return
        }
        launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivityCompat(launchIntent)
        result.success(bestLabel ?: bestPkg)
    }

    private fun levenshtein(a: String, b: String): Int {
        if (a == b) return 0
        if (a.isEmpty()) return b.length
        if (b.isEmpty()) return a.length
        val prev = IntArray(b.length + 1) { it }
        val curr = IntArray(b.length + 1)
        for (i in a.indices) {
            curr[0] = i + 1
            for (j in b.indices) {
                val cost = if (a[i] == b[j]) 0 else 1
                curr[j + 1] = minOf(curr[j] + 1, prev[j + 1] + 1, prev[j] + cost)
            }
            for (j in prev.indices) prev[j] = curr[j]
        }
        return prev[b.length]
    }

    private fun resolveContacts(call: MethodCall, result: MethodChannel.Result) {
        if (ContextCompat.checkSelfPermission(appContext, Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) {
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
        appContext.contentResolver.query(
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

    private fun playMusic(call: MethodCall, result: MethodChannel.Result) {
        val query = call.argument<String>("query")?.trim().orEmpty()
        val pkg = call.argument<String>("packageName")?.trim().orEmpty().ifEmpty { "com.vibeflow.music_player" }
        if (pkg != "com.vibeflow.music_player") {
            throw SecurityException("Music playback is restricted to SpinWave (com.vibeflow.music_player)")
        }
        val pm = appContext.packageManager
        val mediaIntent = Intent(MediaStore.INTENT_ACTION_MEDIA_PLAY_FROM_SEARCH).apply {
            setPackage(pkg)
            putExtra(SearchManager.QUERY, query)
            putExtra("query", query)
            putExtra(MediaStore.EXTRA_MEDIA_FOCUS, "vnd.android.cursor.item/audio")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        if (query.isNotEmpty() && mediaIntent.resolveActivity(pm) != null) {
            startActivityCompat(mediaIntent)
            result.success("intent_sent")
            return
        }
        val launch = pm.getLaunchIntentForPackage(pkg)
            ?: throw IllegalStateException("SpinWave (com.vibeflow.music_player) is not installed on this phone")
        if (query.isNotEmpty()) {
            launch.putExtra(SearchManager.QUERY, query)
            launch.putExtra("noryx_play_query", query)
        }
        launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        startActivityCompat(launch)
        result.success("launched_only")
    }

    private fun openDialer(call: MethodCall, result: MethodChannel.Result) {
        val number = call.argument<String>("number")?.trim().orEmpty()
        if (!Regex("^\\+?[0-9]{6,15}$").matches(number)) throw IllegalArgumentException("Invalid telephone number")
        startActivityCompat(Intent(Intent.ACTION_DIAL, Uri.parse("tel:$number")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        result.success(null)
    }

    private fun placeDirectCall(call: MethodCall, result: MethodChannel.Result) {
        val number = call.argument<String>("number")?.trim().orEmpty()
        if (!Regex("^\\+?[0-9]{6,15}$").matches(number)) throw IllegalArgumentException("Invalid telephone number")
        if (ContextCompat.checkSelfPermission(appContext, Manifest.permission.CALL_PHONE) != PackageManager.PERMISSION_GRANTED) {
            throw SecurityException("Grant Direct Phone Calls permission in NORYX Quick Contacts or Permissions first")
        }
        val intent = Intent(Intent.ACTION_CALL, Uri.parse("tel:$number")).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        val keyguard = appContext.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        if (keyguard?.isKeyguardLocked == true) {
            wakeScreenBriefly(4_000L)
        }
        startActivityCompat(intent)
        result.success(null)
    }

    private fun setTorch(call: MethodCall, result: MethodChannel.Result) {
        val enabled = call.argument<Boolean>("enabled") == true
        if (ContextCompat.checkSelfPermission(appContext, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            throw SecurityException("Grant Camera permission (used only for flashlight torch) in Permissions first")
        }
        val cameraManager = appContext.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val cameraId = cameraManager.cameraIdList.firstOrNull { id ->
            cameraManager.getCameraCharacteristics(id).get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
        } ?: throw IllegalStateException("No flashlight available on this device")
        cameraManager.setTorchMode(cameraId, enabled)
        result.success(enabled)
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
        startActivityCompat(intent)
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

    private fun performUiAction(call: MethodCall, result: MethodChannel.Result) {
        val service = NoryxAccessibilityService.instance
        if (service == null) {
            result.error("ACCESSIBILITY_DISABLED", "Enable NORYX Accessibility in Android Settings.", null)
            return
        }
        val action = call.argument<String>("action")?.trim().orEmpty()
        val nodeId = call.argument<Number>("nodeId")?.toInt()
        val text = call.argument<String>("text")
        val direction = call.argument<String>("direction")
        when (val outcome = service.performUiAction(action, nodeId, text, direction)) {
            is NoryxAccessibilityService.UiActionOutcome.Ok -> result.success(outcome.message)
            is NoryxAccessibilityService.UiActionOutcome.Error -> result.error(outcome.code, outcome.message, null)
        }
    }

    private fun deviceControl(call: MethodCall, result: MethodChannel.Result) {
        val control = call.argument<String>("control")?.trim()?.lowercase(Locale.ROOT).orEmpty()
        val audioManager = appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        when (control) {
            "volume_up" -> {
                audioManager.adjustStreamVolume(
                    AudioManager.STREAM_MUSIC,
                    AudioManager.ADJUST_RAISE,
                    AudioManager.FLAG_SHOW_UI,
                )
                result.success("Volume increased.")
            }
            "volume_down" -> {
                audioManager.adjustStreamVolume(
                    AudioManager.STREAM_MUSIC,
                    AudioManager.ADJUST_LOWER,
                    AudioManager.FLAG_SHOW_UI,
                )
                result.success("Volume decreased.")
            }
            "mute" -> {
                audioManager.adjustStreamVolume(
                    AudioManager.STREAM_MUSIC,
                    AudioManager.ADJUST_MUTE,
                    AudioManager.FLAG_SHOW_UI,
                )
                result.success("Media audio muted.")
            }
            "media_pause" -> {
                dispatchMediaKey(audioManager, KeyEvent.KEYCODE_MEDIA_PAUSE)
                result.success("Paused media playback.")
            }
            "media_resume" -> {
                dispatchMediaKey(audioManager, KeyEvent.KEYCODE_MEDIA_PLAY)
                result.success("Resumed media playback.")
            }
            "media_next" -> {
                dispatchMediaKey(audioManager, KeyEvent.KEYCODE_MEDIA_NEXT)
                result.success("Skipped to the next track.")
            }
            "media_prev" -> {
                dispatchMediaKey(audioManager, KeyEvent.KEYCODE_MEDIA_PREVIOUS)
                result.success("Went back to the previous track.")
            }
            "brightness_up", "brightness_down" -> {
                if (Settings.System.canWrite(appContext)) {
                    val current = runCatching {
                        Settings.System.getInt(appContext.contentResolver, Settings.System.SCREEN_BRIGHTNESS)
                    }.getOrDefault(128)
                    val delta = if (control == "brightness_up") 40 else -40
                    val updated = (current + delta).coerceIn(15, 255)
                    val wrote = runCatching {
                        Settings.System.putInt(appContext.contentResolver, Settings.System.SCREEN_BRIGHTNESS, updated)
                    }.getOrDefault(false)
                    if (wrote) {
                        result.success(
                            if (control == "brightness_up") "Brightness increased." else "Brightness decreased."
                        )
                        return
                    }
                }
                startActivityCompat(Intent(Settings.ACTION_DISPLAY_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                result.success("Opened Display settings so you can adjust brightness safely.")
            }
            else -> result.error("INVALID_CONTROL", "Unsupported device control: $control", null)
        }
    }

    private fun dispatchMediaKey(audioManager: AudioManager, keyCode: Int) {
        val eventTime = SystemClock.uptimeMillis()
        audioManager.dispatchMediaKeyEvent(KeyEvent(eventTime, eventTime, KeyEvent.ACTION_DOWN, keyCode, 0))
        audioManager.dispatchMediaKeyEvent(KeyEvent(eventTime, eventTime, KeyEvent.ACTION_UP, keyCode, 0))
    }

    private fun scheduleReminder(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id") ?: throw IllegalArgumentException("id missing")
        val title = call.argument<String>("title") ?: "NORYX reminder"
        val body = call.argument<String>("body") ?: "You have a reminder."
        val fireAt = call.argument<Number>("fireAt")?.toLong()
            ?: throw IllegalArgumentException("fireAt missing")
        ReminderScheduler.schedule(appContext, id, title, body, fireAt)
        result.success(null)
    }

    private fun cancelReminder(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id") ?: throw IllegalArgumentException("id missing")
        ReminderScheduler.cancel(appContext, id)
        result.success(null)
    }

    private fun acknowledgeReminderTerminalStates(call: MethodCall, result: MethodChannel.Result) {
        val ids = call.argument<List<String>>("ids") ?: emptyList()
        if (ids.size > ReminderRules.MAX_TERMINAL) {
            throw IllegalArgumentException("Too many reminder state acknowledgements.")
        }
        ReminderScheduler.acknowledgeTerminalStates(appContext, ids)
        result.success(null)
    }

    private fun playPcm16(call: MethodCall, result: MethodChannel.Result) {
        val pcm16 = call.argument<ByteArray>("pcm16") ?: return result.success(null)
        val rate = call.argument<Number>("sampleRate")?.toInt() ?: 22050
        if (pcm16.size < 2) return result.success(null)
        ttsExecutor.execute {
            try {
                val sampleCount = pcm16.size / 2
                val floats = FloatArray(sampleCount)
                for (i in 0 until sampleCount) {
                    val lo = pcm16[i * 2].toInt() and 0xFF
                    val hi = pcm16[i * 2 + 1].toInt()
                    val s = (hi shl 8) or lo
                    floats[i] = (s / 32768f).coerceIn(-1f, 1f)
                }
                pcmPlayback.play(SynthesizedSpeech(floats, rate))
                mainHandler.post { result.success(null) }
            } catch (e: Exception) {
                mainHandler.post { result.error("TTS_PLAY_FAILED", e.message ?: e.javaClass.simpleName, null) }
            }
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
                mainHandler.post { result.success(null) }
            } catch (e: Exception) {
                mainHandler.post { result.error("TTS_PLAY_FAILED", e.message ?: e.javaClass.simpleName, null) }
            }
        }
    }

    /**
     * Strictly offline fallback using installed on-device Android TTS voices ONLY.
     * Rejects network-required voices so NORYX never sends speech text to a cloud TTS service.
     */
    private fun speakOfflineSystemTts(call: MethodCall, result: MethodChannel.Result) {
        val text = call.argument<String>("text")?.trim().orEmpty()
        val langTag = call.argument<String>("langTag")?.trim().orEmpty()
        val rate = (call.argument<Number>("speed")?.toFloat() ?: 1.0f).coerceIn(0.6f, 1.8f)
        if (text.isEmpty()) return result.success(false)
        ensureOfflineTts { ready ->
            if (!ready) {
                mainHandler.post { result.success(false) }
                return@ensureOfflineTts
            }
            val tts = offlineTts ?: return@ensureOfflineTts run { mainHandler.post { result.success(false) } }
            val desired = when {
                langTag.isNotEmpty() -> Locale.forLanguageTag(langTag)
                text.any { it in '\u0900'..'\u097F' } -> Locale.forLanguageTag("hi-IN")
                else -> Locale.forLanguageTag("en-IN")
            }
            val voices = runCatching { tts.voices }.getOrNull().orEmpty()
            val offlineVoice = voices.firstOrNull { !it.isNetworkConnectionRequired && it.locale.language == desired.language && it.locale.country == desired.country }
                ?: voices.firstOrNull { !it.isNetworkConnectionRequired && it.locale.language == desired.language }
                ?: voices.firstOrNull { !it.isNetworkConnectionRequired && it.locale.language == "en" }
            if (offlineVoice == null) {
                mainHandler.post { result.success(false) }
                return@ensureOfflineTts
            }
            runCatching { tts.voice = offlineVoice }
            runCatching { tts.setSpeechRate(rate) }
            val id = "noryx-${UUID.randomUUID()}"
            var replied = false
            val finishOnce = { ok: Boolean ->
                val cb = synchronized(offlineTtsLock) {
                    pendingTtsDone.remove(id)
                    if (!replied) {
                        replied = true
                        true
                    } else {
                        false
                    }
                }
                if (cb) {
                    mainHandler.post { result.success(ok) }
                }
            }
            val timeoutRunnable = Runnable { finishOnce(false) }
            mainHandler.postDelayed(timeoutRunnable, 14_000L)
            synchronized(offlineTtsLock) {
                pendingTtsDone[id] = {
                    mainHandler.removeCallbacks(timeoutRunnable)
                    finishOnce(true)
                }
            }
            val params = Bundle().apply {
                putString(TextToSpeech.Engine.KEY_PARAM_UTTERANCE_ID, id)
            }
            val code = tts.speak(text.take(400), TextToSpeech.QUEUE_FLUSH, params, id)
            if (code != TextToSpeech.SUCCESS) {
                mainHandler.removeCallbacks(timeoutRunnable)
                finishOnce(false)
            }
        }
    }

    private fun ensureOfflineTts(onReady: (Boolean) -> Unit) {
        synchronized(offlineTtsLock) {
            if (offlineTtsReady && offlineTts != null) {
                onReady(true)
                return
            }
        }
        mainHandler.post {
            var instance: TextToSpeech? = null
            instance = TextToSpeech(appContext) { status ->
                val ok = status == TextToSpeech.SUCCESS
                synchronized(offlineTtsLock) {
                    if (ok) {
                        offlineTts = instance
                        offlineTtsReady = true
                        instance?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                            override fun onStart(utteranceId: String?) {}
                            override fun onDone(utteranceId: String?) {
                                val cb = synchronized(offlineTtsLock) { utteranceId?.let { pendingTtsDone.remove(it) } }
                                cb?.invoke()
                            }
                            @Deprecated("Deprecated in Java")
                            override fun onError(utteranceId: String?) {
                                val cb = synchronized(offlineTtsLock) { utteranceId?.let { pendingTtsDone.remove(it) } }
                                cb?.invoke()
                            }
                            override fun onError(utteranceId: String?, errorCode: Int) {
                                val cb = synchronized(offlineTtsLock) { utteranceId?.let { pendingTtsDone.remove(it) } }
                                cb?.invoke()
                            }
                        })
                    } else {
                        runCatching { instance?.shutdown() }
                    }
                }
                onReady(ok)
            }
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
        if (!plugins.has(NoryxModelManagerBridge::class.java)) plugins.add(NoryxModelManagerBridge())
        if (!plugins.has(NoryxLocalDataBridge::class.java)) plugins.add(NoryxLocalDataBridge())
        if (!plugins.has(NoryxGeminiBridge::class.java)) plugins.add(NoryxGeminiBridge())
        if (!plugins.has(NoryxGmailBridge::class.java)) plugins.add(NoryxGmailBridge())
        if (!plugins.has(NoryxActionBridge::class.java)) plugins.add(NoryxActionBridge())
    }
}
