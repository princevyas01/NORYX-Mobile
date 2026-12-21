package com.noryx.mobile.voice

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.Handler
import android.os.Looper
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import java.util.concurrent.Executors
import java.util.concurrent.Future

/**
 * Microphone-service lifecycle adapter.
 *
 * It only starts from an explicit foreground UI action. It is NOT sticky,
 * has no boot receiver, and does not restore listening after process death.
 * A VoiceRuntimeFactory must be registered by the real application; without
 * it, the service fails closed instead of showing a fake "listening" state.
 */
class NoryxVoiceForegroundService : Service() {
    interface VoiceRuntime : AutoCloseable {
        fun start(onStatus: (String) -> Unit)
        override fun close()
    }

    fun interface VoiceRuntimeFactory {
        fun create(service: NoryxVoiceForegroundService): VoiceRuntime
    }

    @Volatile private var runtime: VoiceRuntime? = null
    private val startupExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "NoryxVoiceStartup").apply { isDaemon = true }
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private var startupTask: Future<*>? = null
    @Volatile private var generation = 0L

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                stopRuntime()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelfResult(startId)
                return START_NOT_STICKY
            }
            ACTION_START -> startRuntime(startId)
            else -> {
                stopSelfResult(startId)
                return START_NOT_STICKY
            }
        }
        return START_NOT_STICKY
    }

    private fun startRuntime(startId: Int) {
        if (runtime != null || startupTask?.isDone == false) return
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            publishStatus("permission_required")
            stopSelfResult(startId)
            return
        }

        try {
            startForegroundCompat("Loading offline voice models")
            val factory = NoryxVoiceRuntimeRegistry.factory
                ?: throw IllegalStateException("No offline voice runtime is registered")
            val currentGeneration = ++generation
            publishStatus("loading_offline_models")
            startupTask = startupExecutor.submit {
                var created: VoiceRuntime? = null
                try {
                    created = factory.create(this)
                    if (currentGeneration != generation) {
                        runCatching { created.close() }
                        return@submit
                    }
                    runtime = created
                    created.start(::publishStatus)
                    if (currentGeneration == generation) publishStatus("armed")
                    else {
                        runtime = null
                        runCatching { created.close() }
                    }
                } catch (failure: Throwable) {
                    runtime = null
                    runCatching { created?.close() }
                    publishStatus("start_failed:${failure.javaClass.simpleName}")
                    mainHandler.post {
                        if (currentGeneration == generation) {
                            stopForeground(STOP_FOREGROUND_REMOVE)
                            stopSelfResult(startId)
                        }
                    }
                } finally {
                    mainHandler.post {
                        if (currentGeneration == generation) startupTask = null
                    }
                }
            }
        } catch (failure: Throwable) {
            publishStatus("start_failed:${failure.javaClass.simpleName}")
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelfResult(startId)
        }
    }

    private fun startForegroundCompat(message: String) {
        val notification = buildNotification(message)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun stopRuntime() {
        generation += 1L
        startupTask?.cancel(true)
        startupTask = null
        val active = runtime
        runtime = null
        if (active != null) {
            runCatching { startupExecutor.execute { runCatching { active.close() } } }
        }
        publishStatus("stopped")
    }

    override fun onDestroy() {
        stopRuntime()
        startupExecutor.shutdown()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    "NORYX voice assistant",
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = "Visible status while NORYX microphone listening is active"
                    setShowBadge(false)
                }
            )
        }
    }

    private fun buildNotification(message: String): Notification {
        val stopIntent = Intent(this, NoryxVoiceForegroundService::class.java).setAction(ACTION_STOP)
        val stopPendingIntent = PendingIntent.getService(
            this,
            4102,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle("NORYX voice assistant")
            .setContentText(message)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .addAction(android.R.drawable.ic_media_pause, "Stop listening", stopPendingIntent)
            .build()
    }

    private fun publishStatus(value: String) {
        getSharedPreferences(PREFS, MODE_PRIVATE).edit().putString(STATUS_KEY, value).apply()
        sendBroadcast(
            Intent(ACTION_STATUS_CHANGED)
                .setPackage(packageName)
                .putExtra(EXTRA_STATUS, value)
        )
    }

    companion object {
        const val ACTION_START = "com.noryx.mobile.voice.START"
        const val ACTION_STOP = "com.noryx.mobile.voice.STOP"
        const val ACTION_STATUS_CHANGED = "com.noryx.mobile.voice.STATUS"
        const val EXTRA_STATUS = "status"
        const val PREFS = "noryx_voice_status"
        const val STATUS_KEY = "state"
        const val CHANNEL_ID = "noryx_voice"
        const val NOTIFICATION_ID = 4101
    }
}

object NoryxVoiceRuntimeRegistry {
    @Volatile
    var factory: NoryxVoiceForegroundService.VoiceRuntimeFactory? = null
}
