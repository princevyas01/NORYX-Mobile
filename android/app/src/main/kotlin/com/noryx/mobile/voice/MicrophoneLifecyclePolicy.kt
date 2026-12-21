package com.noryx.mobile.voice

/**
 * Platform-independent policy core for NORYX's Android microphone lifecycle.
 *
 * This is deliberately not an Android Service implementation. The real Android
 * adapter must query current OS permission/visibility state, own AudioRecord and
 * the foreground service, and execute the returned effects serially.
 */
object MicrophoneLifecyclePolicy {
    enum class State {
        STOPPED,
        STARTING,
        ARMED,
        WOKEN,
        PROCESSING,
        SPEAKING,
        SESSION,
        STOPPING,
        RECOVERABLE_ERROR,
    }

    enum class FailureCode {
        DEVICE_API_UNSUPPORTED,
        START_NOT_USER_INITIATED,
        ACTIVITY_NOT_VISIBLE,
        RECORD_AUDIO_NOT_GRANTED,
        FOREGROUND_SERVICE_PERMISSION_MISSING,
        MICROPHONE_FGS_TYPE_MISSING,
        MICROPHONE_FGS_PERMISSION_MISSING,
        NOTIFICATION_CHANNEL_NOT_READY,
        NOTIFICATION_PERMISSION_REQUIRED_BY_PRODUCT_POLICY,
        MICROPHONE_PRIVACY_DISABLED,
        FOREGROUND_SERVICE_START_FAILED,
        AUDIO_PIPELINE_FAILED,
        AUDIO_FOCUS_LOST,
        PERMISSION_REVOKED,
        SERVICE_DIED,
        NOTIFICATION_PERMISSION_REVOKED,
    }

    enum class Resource {
        MICROPHONE_CAPTURE,
        KEYWORD_SPOTTER,
        ASR,
        TTS,
        MICROPHONE_FOREGROUND_SERVICE,
    }

    enum class Effect {
        START_MICROPHONE_FOREGROUND_SERVICE,
        START_KEYWORD_SPOTTING_ONLY,
        SWITCH_TO_BOUNDED_COMMAND_CAPTURE,
        STOP_AUDIO_CAPTURE,
        CLEAR_AUDIO_BUFFERS,
        UNLOAD_KEYWORD_SPOTTER,
        LOAD_ASR_AND_TRANSCRIBE,
        UNLOAD_ASR,
        START_FOLLOW_UP_CAPTURE,
        LOAD_TTS_AND_SPEAK,
        UNLOAD_TTS,
        RESTART_KEYWORD_SPOTTING_ONLY,
        STOP_MICROPHONE_FOREGROUND_SERVICE,
        REPORT_RECOVERABLE_FAILURE,
    }

    data class PlatformReadiness(
        val deviceApiLevel: Int,
        val targetSdk: Int,
        val userInitiated: Boolean,
        val activityVisible: Boolean,
        val recordAudioGranted: Boolean,
        val foregroundServicePermissionDeclared: Boolean,
        val microphoneFgsTypeDeclared: Boolean,
        val microphoneFgsPermissionDeclared: Boolean,
        val notificationChannelReady: Boolean,
        val notificationPermissionGranted: Boolean,
        val microphonePrivacyEnabled: Boolean,
    )

    data class Snapshot(
        val state: State = State.STOPPED,
        val generation: Long = 0L,
        val failure: FailureCode? = null,
    )

    sealed class Event {
        data class ArmRequested(val readiness: PlatformReadiness) : Event()
        data class ForegroundServiceReady(val generation: Long) : Event()
        data class WakePhraseDetected(val generation: Long) : Event()
        data class CommandCaptureCompleted(val generation: Long) : Event()
        data class ResponseReady(val generation: Long) : Event()
        data class SpeechPlaybackCompleted(val generation: Long) : Event()
        data class FollowUpSegmentCaptured(val generation: Long) : Event()
        data class SessionExpired(val generation: Long) : Event()
        data class DisarmRequested(val generation: Long) : Event()
        data class ForegroundServiceStopped(val generation: Long) : Event()
        data class ForegroundServiceStartFailed(val generation: Long) : Event()
        data class PermissionRevoked(val generation: Long) : Event()
        data class NotificationPermissionRevoked(val generation: Long) : Event()
        data class MicrophonePrivacyDisabled(val generation: Long) : Event()
        data class AudioFocusLost(val generation: Long) : Event()
        data class AudioPipelineFailed(val generation: Long) : Event()
        data class ForegroundServiceDied(val generation: Long) : Event()
        data object ProcessRestarted : Event()
        data object AppBackgrounded : Event()
    }

    data class Decision(
        val snapshot: Snapshot,
        val effects: List<Effect> = emptyList(),
        val accepted: Boolean = true,
        val blockedBy: FailureCode? = null,
        val explanation: String? = null,
    )

    fun reduce(current: Snapshot, event: Event): Decision {
        if (event === Event.ProcessRestarted) {
            // A process restart must never restore a persisted ARMED state.
            val nextGeneration = current.generation + 1L
            return Decision(
                Snapshot(State.STOPPED, nextGeneration),
                listOf(
                    Effect.STOP_AUDIO_CAPTURE,
                    Effect.CLEAR_AUDIO_BUFFERS,
                    Effect.UNLOAD_KEYWORD_SPOTTER,
                    Effect.UNLOAD_ASR,
                    Effect.UNLOAD_TTS,
                    Effect.STOP_MICROPHONE_FOREGROUND_SERVICE,
                ),
            )
        }

        if (event === Event.AppBackgrounded) {
            // An already-started, valid microphone FGS may continue. A background
            // event is never an instruction to start or restart microphone capture.
            return Decision(current)
        }

        if (event is Event.ArmRequested) {
            if (current.state != State.STOPPED) {
                return rejected(current, "Arm is valid only from STOPPED; wait for confirmed service teardown after an error.")
            }
            val failure = preflightFailure(event.readiness)
            if (failure != null) {
                return Decision(
                    snapshot = current,
                    accepted = false,
                    blockedBy = failure,
                    explanation = "Microphone arming preflight failed: ${failure.name}.",
                )
            }
            return Decision(
                Snapshot(State.STARTING, current.generation + 1L),
                listOf(Effect.START_MICROPHONE_FOREGROUND_SERVICE),
            )
        }

        val callbackGeneration = callbackGeneration(event)
        if (callbackGeneration != null && callbackGeneration != current.generation) {
            return Decision(
                snapshot = current,
                accepted = false,
                explanation = "Ignored stale lifecycle callback from generation $callbackGeneration.",
            )
        }

        return when (event) {
            is Event.ForegroundServiceReady -> when (current.state) {
                State.STARTING -> Decision(
                    Snapshot(State.ARMED, current.generation),
                    listOf(Effect.START_KEYWORD_SPOTTING_ONLY),
                )
                else -> rejected(current, "Foreground service readiness is unexpected in ${current.state}.")
            }

            is Event.WakePhraseDetected -> when (current.state) {
                State.ARMED -> Decision(
                    Snapshot(State.WOKEN, current.generation),
                    listOf(Effect.SWITCH_TO_BOUNDED_COMMAND_CAPTURE),
                )
                else -> rejected(current, "Wake events are accepted only while ARMED.")
            }

            is Event.CommandCaptureCompleted -> when (current.state) {
                State.WOKEN -> Decision(
                    Snapshot(State.PROCESSING, current.generation),
                    listOf(
                        Effect.STOP_AUDIO_CAPTURE,
                        Effect.CLEAR_AUDIO_BUFFERS,
                        Effect.UNLOAD_KEYWORD_SPOTTER,
                        Effect.LOAD_ASR_AND_TRANSCRIBE,
                    ),
                )
                else -> rejected(current, "Command capture completion is unexpected in ${current.state}.")
            }

            is Event.ResponseReady -> when (current.state) {
                State.PROCESSING -> Decision(
                    Snapshot(State.SPEAKING, current.generation),
                    listOf(Effect.UNLOAD_ASR, Effect.LOAD_TTS_AND_SPEAK),
                )
                else -> rejected(current, "A response can be spoken only after PROCESSING.")
            }

            is Event.SpeechPlaybackCompleted -> when (current.state) {
                State.SPEAKING -> Decision(
                    Snapshot(State.SESSION, current.generation),
                    listOf(Effect.UNLOAD_TTS, Effect.START_FOLLOW_UP_CAPTURE),
                )
                else -> rejected(current, "Speech completion is unexpected in ${current.state}.")
            }

            is Event.FollowUpSegmentCaptured -> when (current.state) {
                State.SESSION -> Decision(
                    Snapshot(State.PROCESSING, current.generation),
                    listOf(
                        Effect.STOP_AUDIO_CAPTURE,
                        Effect.CLEAR_AUDIO_BUFFERS,
                        Effect.LOAD_ASR_AND_TRANSCRIBE,
                    ),
                )
                else -> rejected(current, "Follow-up capture is unexpected in ${current.state}.")
            }

            is Event.SessionExpired -> when (current.state) {
                State.SESSION -> Decision(
                    Snapshot(State.ARMED, current.generation),
                    listOf(
                        Effect.STOP_AUDIO_CAPTURE,
                        Effect.CLEAR_AUDIO_BUFFERS,
                        Effect.RESTART_KEYWORD_SPOTTING_ONLY,
                    ),
                )
                else -> rejected(current, "Session expiry is unexpected in ${current.state}.")
            }

            is Event.DisarmRequested -> when (current.state) {
                State.STOPPED -> Decision(current)
                State.STOPPING -> Decision(current)
                else -> beginStop(current)
            }

            is Event.ForegroundServiceStopped -> when (current.state) {
                State.STOPPING, State.STARTING, State.RECOVERABLE_ERROR -> Decision(
                    Snapshot(State.STOPPED, current.generation),
                    listOf(
                        Effect.STOP_AUDIO_CAPTURE,
                        Effect.CLEAR_AUDIO_BUFFERS,
                        Effect.UNLOAD_KEYWORD_SPOTTER,
                        Effect.UNLOAD_ASR,
                        Effect.UNLOAD_TTS,
                    ),
                )
                else -> rejected(current, "Service-stop acknowledgement is unexpected in ${current.state}.")
            }

            is Event.ForegroundServiceStartFailed -> failClosed(current, FailureCode.FOREGROUND_SERVICE_START_FAILED)
            is Event.PermissionRevoked -> failClosed(current, FailureCode.PERMISSION_REVOKED)
            is Event.NotificationPermissionRevoked -> failClosed(current, FailureCode.NOTIFICATION_PERMISSION_REVOKED)
            is Event.MicrophonePrivacyDisabled -> failClosed(current, FailureCode.MICROPHONE_PRIVACY_DISABLED)
            is Event.AudioFocusLost -> failClosed(current, FailureCode.AUDIO_FOCUS_LOST)
            is Event.AudioPipelineFailed -> failClosed(current, FailureCode.AUDIO_PIPELINE_FAILED)
            is Event.ForegroundServiceDied -> failClosed(current, FailureCode.SERVICE_DIED)
            Event.ProcessRestarted, Event.AppBackgrounded, is Event.ArmRequested -> error("Handled above")
        }
    }

    private fun preflightFailure(readiness: PlatformReadiness): FailureCode? {
        if (readiness.deviceApiLevel < 26) return FailureCode.DEVICE_API_UNSUPPORTED
        if (!readiness.userInitiated) return FailureCode.START_NOT_USER_INITIATED
        if (!readiness.activityVisible) return FailureCode.ACTIVITY_NOT_VISIBLE
        if (!readiness.recordAudioGranted) return FailureCode.RECORD_AUDIO_NOT_GRANTED
        if (readiness.targetSdk >= 28 && !readiness.foregroundServicePermissionDeclared) {
            return FailureCode.FOREGROUND_SERVICE_PERMISSION_MISSING
        }
        if (readiness.deviceApiLevel >= 34 && readiness.targetSdk >= 34) {
            if (!readiness.microphoneFgsTypeDeclared) return FailureCode.MICROPHONE_FGS_TYPE_MISSING
            if (!readiness.microphoneFgsPermissionDeclared) return FailureCode.MICROPHONE_FGS_PERMISSION_MISSING
        }
        if (!readiness.notificationChannelReady) return FailureCode.NOTIFICATION_CHANNEL_NOT_READY
        if (readiness.deviceApiLevel >= 33 && !readiness.notificationPermissionGranted) {
            return FailureCode.NOTIFICATION_PERMISSION_REQUIRED_BY_PRODUCT_POLICY
        }
        if (!readiness.microphonePrivacyEnabled) return FailureCode.MICROPHONE_PRIVACY_DISABLED
        return null
    }

    private fun callbackGeneration(event: Event): Long? = when (event) {
        is Event.ForegroundServiceReady -> event.generation
        is Event.WakePhraseDetected -> event.generation
        is Event.CommandCaptureCompleted -> event.generation
        is Event.ResponseReady -> event.generation
        is Event.SpeechPlaybackCompleted -> event.generation
        is Event.FollowUpSegmentCaptured -> event.generation
        is Event.SessionExpired -> event.generation
        is Event.DisarmRequested -> event.generation
        is Event.ForegroundServiceStopped -> event.generation
        is Event.ForegroundServiceStartFailed -> event.generation
        is Event.PermissionRevoked -> event.generation
        is Event.NotificationPermissionRevoked -> event.generation
        is Event.MicrophonePrivacyDisabled -> event.generation
        is Event.AudioFocusLost -> event.generation
        is Event.AudioPipelineFailed -> event.generation
        is Event.ForegroundServiceDied -> event.generation
        Event.ProcessRestarted, Event.AppBackgrounded, is Event.ArmRequested -> null
    }

    private fun beginStop(current: Snapshot): Decision = Decision(
        Snapshot(State.STOPPING, current.generation + 1L),
        listOf(
            Effect.STOP_AUDIO_CAPTURE,
            Effect.CLEAR_AUDIO_BUFFERS,
            Effect.UNLOAD_KEYWORD_SPOTTER,
            Effect.UNLOAD_ASR,
            Effect.UNLOAD_TTS,
            Effect.STOP_MICROPHONE_FOREGROUND_SERVICE,
        ),
    )

    private fun failClosed(current: Snapshot, failure: FailureCode): Decision {
        if (current.state == State.STOPPED) {
            return Decision(Snapshot(State.RECOVERABLE_ERROR, current.generation + 1L, failure), listOf(Effect.REPORT_RECOVERABLE_FAILURE))
        }
        return Decision(
            Snapshot(State.RECOVERABLE_ERROR, current.generation + 1L, failure),
            listOf(
                Effect.STOP_AUDIO_CAPTURE,
                Effect.CLEAR_AUDIO_BUFFERS,
                Effect.UNLOAD_KEYWORD_SPOTTER,
                Effect.UNLOAD_ASR,
                Effect.UNLOAD_TTS,
                Effect.STOP_MICROPHONE_FOREGROUND_SERVICE,
                Effect.REPORT_RECOVERABLE_FAILURE,
            ),
        )
    }

    private fun rejected(current: Snapshot, explanation: String): Decision = Decision(
        snapshot = current,
        accepted = false,
        explanation = explanation,
    )

    fun invariantViolations(snapshot: Snapshot, activeResources: Set<Resource>): List<String> {
        val violations = mutableListOf<String>()
        fun requireResources(vararg required: Resource) {
            required.filterNot(activeResources::contains).forEach {
                violations += "${snapshot.state} requires resource $it."
            }
        }
        fun forbidResources(vararg forbidden: Resource) {
            forbidden.filter(activeResources::contains).forEach {
                violations += "${snapshot.state} must not retain resource $it."
            }
        }

        when (snapshot.state) {
            State.STOPPED -> {
                if (activeResources.isNotEmpty()) violations += "STOPPED cannot retain any microphone, service or model resource."
            }
            State.STARTING -> forbidResources(Resource.MICROPHONE_CAPTURE, Resource.KEYWORD_SPOTTER, Resource.ASR, Resource.TTS)
            State.ARMED -> {
                requireResources(Resource.MICROPHONE_FOREGROUND_SERVICE, Resource.MICROPHONE_CAPTURE, Resource.KEYWORD_SPOTTER)
                forbidResources(Resource.ASR, Resource.TTS)
            }
            State.WOKEN -> {
                requireResources(Resource.MICROPHONE_FOREGROUND_SERVICE, Resource.MICROPHONE_CAPTURE)
                forbidResources(Resource.ASR, Resource.TTS)
            }
            State.PROCESSING -> {
                requireResources(Resource.MICROPHONE_FOREGROUND_SERVICE, Resource.ASR)
                forbidResources(Resource.MICROPHONE_CAPTURE, Resource.KEYWORD_SPOTTER, Resource.TTS)
            }
            State.SPEAKING -> {
                requireResources(Resource.MICROPHONE_FOREGROUND_SERVICE, Resource.TTS)
                forbidResources(Resource.MICROPHONE_CAPTURE, Resource.KEYWORD_SPOTTER, Resource.ASR)
            }
            State.SESSION -> {
                requireResources(Resource.MICROPHONE_FOREGROUND_SERVICE, Resource.MICROPHONE_CAPTURE)
                forbidResources(Resource.KEYWORD_SPOTTER, Resource.ASR, Resource.TTS)
            }
            State.STOPPING, State.RECOVERABLE_ERROR -> {
                // The service may still exist until the stop acknowledgement arrives,
                // but microphone and inference resources must already be gone.
                forbidResources(Resource.MICROPHONE_CAPTURE, Resource.KEYWORD_SPOTTER, Resource.ASR, Resource.TTS)
            }
        }
        return violations
    }
}
