package com.noryx.mobile

import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.util.Log
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * Thin Activity host backed by the single cached process-wide [FlutterEngine] in
 * [NoryxEngineHolder]. All MethodChannels, EventChannels, bridges, TTS playback,
 * and overlay coordination live inside [NoryxVoiceChannelHost] so background voice
 * survives Activity teardown and swipe-from-Recents.
 */
class MainActivity : FlutterFragmentActivity() {
    private val actionWakeOverlay = "com.noryx.mobile.ACTION_WAKE_OVERLAY"
    private val wakeNotificationId = 6401
    private var lastHandledWakeIntentHash: Int = 0

    override fun provideFlutterEngine(context: Context): FlutterEngine =
        NoryxEngineHolder.getOrCreate(applicationContext)

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        // Do NOT call super.configureFlutterEngine(flutterEngine): NoryxEngineHolder
        // already registered plugins once via GeneratedPluginRegistrant.
        NoryxVoiceChannelHost.get(applicationContext).attachActivity(this)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        NoryxVoiceChannelHost.get(applicationContext).detachActivity(this)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        NoryxVoiceChannelHost.get(applicationContext).attachActivity(this)
        if (!VoiceCaptureService.hasActiveCapture()) {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.cancel(6301)
            manager.cancel(wakeNotificationId)
        }
        handleWakeIntentIfNeeded(intent)
    }

    override fun onResume() {
        super.onResume()
        NoryxVoiceChannelHost.get(applicationContext).setActivityResumed(this, true)
        if (!VoiceCaptureService.hasActiveCapture()) {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.cancel(6301)
            manager.cancel(wakeNotificationId)
        }
        // Reconcile any alarm registrations missed by an interrupted boot broadcast.
        try {
            ReminderScheduler.reschedulePending(this, afterBoot = false)
        } catch (_: Exception) {
            // Keep app startup available; the durable reminder ledger is retained for retry.
        }
    }

    override fun onPause() {
        NoryxVoiceChannelHost.get(applicationContext).setActivityResumed(this, false)
        super.onPause()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleWakeIntentIfNeeded(intent)
    }

    override fun onDestroy() {
        NoryxVoiceChannelHost.get(applicationContext).detachActivity(this)
        // Phase 3: Do NOT stop VoiceCaptureService when Activity is destroyed while
        // the cached engine stays alive. Capture stops on explicit user Stop or
        // actual engine teardown.
        super.onDestroy()
    }

    private fun handleWakeIntentIfNeeded(intent: Intent?) {
        if (intent?.action != actionWakeOverlay) return
        val identity = System.identityHashCode(intent)
        if (identity == lastHandledWakeIntentHash) return
        lastHandledWakeIntentHash = identity
        val host = NoryxVoiceChannelHost.get(applicationContext)
        Log.i("NORYX-VOICE", "wake intent handled activityResumed=${host.activityResumed}")
        val label = intent.getStringExtra("wake_label") ?: "Hey Jarvis"
        host.applyLockScreenWakeFlags(true)
        host.emitWakeOverlay(label)
    }
}
