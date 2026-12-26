package com.noryx.mobile

import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.service.voice.VoiceInteractionService
import android.util.Log

/**
 * Allows the user to select NORYX as Android's default digital assistant.
 * Grants the documented VoiceInteractionService foreground-service microphone
 * exemption when bound, without bypassing Keyguard or permissions.
 */
class NoryxVoiceInteractionService : VoiceInteractionService() {
    companion object {
        private const val TAG = "NORYX-VOICE"
        @Volatile var isBound: Boolean = false
            private set
    }

    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onReady() {
        super.onReady()
        isBound = true
        Log.i(TAG, "VIS onReady isBound=true")
        mainHandler.post {
            val engineReady = runCatching {
                NoryxEngineHolder.getOrCreate(applicationContext)
                true
            }.onFailure { err ->
                Log.i(TAG, "VIS engine init failed err=${err.javaClass.simpleName}")
            }.getOrDefault(false)

            val armedByUser = VoiceCaptureService.getArmedPref(applicationContext)
            if (armedByUser && !VoiceCaptureService.hasActiveCapture()) {
                if (engineReady) {
                    NoryxVoiceChannelHost.get(applicationContext).emitAssistantTrigger("vis_recreate")
                } else {
                    VoiceCaptureService.showRearmNotification(
                        applicationContext,
                        "Tap to resume NORYX voice activation."
                    )
                }
            }
        }
    }

    override fun onShutdown() {
        isBound = false
        Log.i(TAG, "VIS onShutdown isBound=false")
        super.onShutdown()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        Log.i(TAG, "VIS onTaskRemoved armedPref=${VoiceCaptureService.getArmedPref(applicationContext)}")
        super.onTaskRemoved(rootIntent)
    }
}
