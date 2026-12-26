package com.noryx.mobile

import android.content.Context
import android.os.Bundle
import android.service.voice.VoiceInteractionSession
import android.service.voice.VoiceInteractionSessionService
import android.util.Log

/**
 * Minimal VoiceInteractionSession that triggers NORYX's compact floating overlay
 * and emits an assistant_trigger event, then hides the fullscreen OS session window
 * so the user's current app remains visible underneath.
 */
class NoryxVoiceInteractionSessionService : VoiceInteractionSessionService() {
    override fun onNewSession(args: Bundle?): VoiceInteractionSession =
        NoryxVoiceInteractionSession(this)

    private class NoryxVoiceInteractionSession(
        context: Context,
    ) : VoiceInteractionSession(context) {
        override fun onShow(args: Bundle?, showFlags: Int) {
            super.onShow(args, showFlags)
            val appContext = context.applicationContext
            Log.i("NORYX-VOICE", "VIS session onShow flags=$showFlags")
            runCatching { NoryxEngineHolder.getOrCreate(appContext) }
            val host = NoryxVoiceChannelHost.get(appContext)
            val shown = VoiceCaptureService.showOrUpdateOverlay(appContext, "listening", "Listening…", null)
            if (!shown && !host.activityResumed) {
                host.triggerWakeOverlay("Listening…")
            }
            host.emitAssistantTrigger("vis_session")
            hide()
        }
    }
}
