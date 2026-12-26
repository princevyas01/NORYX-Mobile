package com.noryx.mobile

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.sqrt

/**
 * Explicitly started, user-visible microphone foreground service.
 * It is never started from BOOT_COMPLETED and is not sticky across process death.
 * Raw audio is streamed to Flutter memory only; it is never persisted here.
 */
class VoiceCaptureService : Service() {
    companion object {
        const val ACTION_START = "com.noryx.mobile.voice.START"
        const val ACTION_STOP = "com.noryx.mobile.voice.STOP"
        const val ACTION_UPDATE_OVERLAY = "com.noryx.mobile.voice.UPDATE_OVERLAY"
        const val EXTRA_CAPTURE_ID = "com.noryx.mobile.voice.CAPTURE_ID"
        const val EXTRA_OVERLAY_STATE = "com.noryx.mobile.voice.OVERLAY_STATE"
        const val EXTRA_OVERLAY_TEXT = "com.noryx.mobile.voice.OVERLAY_TEXT"
        const val EXTRA_OVERLAY_AUTO_HIDE_MS = "com.noryx.mobile.voice.OVERLAY_AUTO_HIDE_MS"
        private const val DIAG_TAG = "NORYX-VOICE"
        private const val DIAG_SUMMARY_INTERVAL_MS = 2_000L
        private const val AUDIO_SOURCE_NAME = "VOICE_RECOGNITION"
        private const val VOICE_PREFS_NAME = "noryx_voice_prefs"
        private const val PREF_ARMED_BY_USER = "armed_by_user"
        private const val CHANNEL_ID = "noryx_voice_capture"
        private const val REARM_CHANNEL_ID = "noryx_rearm_alerts"
        private const val NOTIFICATION_ID = 6301
        private const val REARM_NOTIFICATION_ID = 6405
        private const val SAMPLE_RATE = 16_000
        private const val SAMPLES_PER_FRAME = 1_600 // 100 ms
        private const val WAKE_LOCK_TIMEOUT_MS = 10L * 60L * 1000L
        private const val WAKE_LOCK_RENEW_INTERVAL_MS = 8L * 60L * 1000L

        private val diagFramesRead = AtomicLong(0L)
        private val diagRmsBits = AtomicLong(0L)
        private val diagPeakBits = AtomicLong(0L)
        private val diagZeroFrames = AtomicLong(0L)
        private val diagAudioSource = AtomicReference(AUDIO_SOURCE_NAME)
        private val diagIsClientSilenced = AtomicReference<Boolean?>(null)
        @Volatile var lastActivityResumed: Boolean = false

        fun getDiagCounters(activityResumed: Boolean = lastActivityResumed): Map<String, Any?> = mapOf(
            "framesRead" to diagFramesRead.get(),
            "rms" to java.lang.Double.longBitsToDouble(diagRmsBits.get()),
            "peak" to java.lang.Double.longBitsToDouble(diagPeakBits.get()),
            "zeroFrames" to diagZeroFrames.get(),
            "audioSource" to diagAudioSource.get(),
            "isClientSilenced" to diagIsClientSilenced.get(),
            "overflowCount" to VoiceAudioStream.getOverflowCount(),
            "droppedNoSink" to VoiceAudioStream.getDroppedNoSink(),
            "activityResumed" to activityResumed,
        )

        private fun resetSessionDiagCounters() {
            diagFramesRead.set(0L)
            diagRmsBits.set(0L)
            diagPeakBits.set(0L)
            diagZeroFrames.set(0L)
            diagAudioSource.set(AUDIO_SOURCE_NAME)
            diagIsClientSilenced.set(null)
        }

        // Process-wide reservation survives Android Service instance teardown.
        // A reader blocked in an OEM AudioRecord driver must prevent a newly
        // created Service instance from opening a second microphone reader.
        private val processReaderLock = Any()
        private val stoppedAckLock = Any()
        private val publishedStoppedIds = linkedSetOf<String>()
        private val cancelledCaptureIds = linkedSetOf<String>()
        private var latestRequestedCaptureId: String? = null
        private data class ProcessReaderReservation(
            val owner: VoiceCaptureService,
            val ownerCaptureId: String,
            var thread: Thread? = null,
            var startReturned: Boolean = false,
            val waitingCaptureIds: MutableSet<String> = linkedSetOf(),
        )
        private var processReaderReservation: ProcessReaderReservation? = null

        private fun markCaptureCancelled(captureId: String) {
            synchronized(stoppedAckLock) {
                cancelledCaptureIds.add(captureId)
                while (cancelledCaptureIds.size > 64) {
                    cancelledCaptureIds.remove(cancelledCaptureIds.first())
                }
            }
        }

        private fun isCaptureCancelled(captureId: String): Boolean = synchronized(stoppedAckLock) {
            captureId in cancelledCaptureIds
        }

        private fun emitStoppedIdOnce(captureId: String) {
            val shouldEmit = synchronized(stoppedAckLock) {
                if (!publishedStoppedIds.add(captureId)) {
                    if (latestRequestedCaptureId == captureId) latestRequestedCaptureId = null
                    false
                } else {
                    while (publishedStoppedIds.size > 64) {
                        publishedStoppedIds.remove(publishedStoppedIds.first())
                    }
                    if (latestRequestedCaptureId == captureId) latestRequestedCaptureId = null
                    true
                }
            }
            if (shouldEmit) {
                Log.i(DIAG_TAG, "status=stopped captureIdPresent=${captureId.isNotEmpty()}")
                VoiceAudioStream.emit(mapOf(
                    "type" to "status",
                    "status" to "stopped",
                    "captureId" to captureId,
                ))
            }
        }

        private fun publishReaderExit(reservation: ProcessReaderReservation) {
            // The reservation has already been detached under processReaderLock.
            // Snapshot the waiter set under the same lock: a stop request can
            // register a correlated ID concurrently with a reader-exit sweep.
            // Once detached, no new waiter can be added to this reservation.
            val waitingIds = synchronized(processReaderLock) {
                reservation.waitingCaptureIds.toList()
            }
            // Use the immutable owner ID captured at reservation time. The
            // Service instance may already have received a later start request
            // by the time a delayed reader-exit watcher runs.
            reservation.owner.emitStoppedForCaptureId(reservation.ownerCaptureId)
            waitingIds.filter { it != reservation.ownerCaptureId }
                .forEach { waitingId -> reservation.owner.emitStoppedForCaptureId(waitingId) }
            reservation.owner.onProcessReaderLeaseReleased(reservation.thread)
        }

        private fun hasProcessReaderReservation(): Boolean {
            val completed = synchronized(processReaderLock) {
                val current = processReaderReservation
                if (current != null && current.thread?.let { current.startReturned && !it.isAlive } == true) {
                    processReaderReservation = null
                    current
                } else {
                    null
                }
            }
            if (completed != null) publishReaderExit(completed)
            return synchronized(processReaderLock) { processReaderReservation != null }
        }

        private fun reserveProcessReader(owner: VoiceCaptureService, thread: Thread): Boolean {
            // Reserve before constructing/starting AudioRecord. Reserving only
            // after startRecording() allowed two Service instances to briefly
            // open competing recorders before either published its reader.
            if (hasProcessReaderReservation()) return false
            return synchronized(processReaderLock) {
                if (processReaderReservation != null) {
                    false
                } else {
                    processReaderReservation = ProcessReaderReservation(
                        owner = owner,
                        ownerCaptureId = owner.captureId.orEmpty(),
                        thread = thread,
                    )
                    true
                }
            }
        }

        private fun markProcessReaderStarted(thread: Thread) {
            synchronized(processReaderLock) {
                processReaderReservation?.takeIf { it.thread === thread }?.startReturned = true
            }
        }

        private fun registerPendingCaptureAck(captureId: String): Boolean = synchronized(processReaderLock) {
            val current = processReaderReservation ?: return@synchronized false
            current.waitingCaptureIds.add(captureId)
            true
        }

        private fun releaseProcessReader(owner: VoiceCaptureService) {
            // Used only when startup failed before a live reader acquired the
            // microphone. A null/dead thread can be released; a live thread
            // retains the process lease until its exit is independently proven.
            val aborted = synchronized(processReaderLock) {
                val current = processReaderReservation
                if (current != null && current.owner === owner && current.thread?.isAlive != true) {
                    processReaderReservation = null
                    current
                } else {
                    null
                }
            }
            if (aborted != null) publishReaderExit(aborted)
        }

        private fun completeProcessReader(thread: Thread) {
            val completed = synchronized(processReaderLock) {
                val current = processReaderReservation
                if (current != null && current.thread === thread && !thread.isAlive) {
                    processReaderReservation = null
                    current
                } else {
                    null
                }
            }
            if (completed != null) publishReaderExit(completed)
        }

        fun setArmedPref(context: Context, armed: Boolean) {
            context.applicationContext
                .getSharedPreferences(VOICE_PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putBoolean(PREF_ARMED_BY_USER, armed)
                .apply()
            Log.i(DIAG_TAG, "armed_pref updated armed_by_user=$armed")
        }

        fun getArmedPref(context: Context): Boolean =
            context.applicationContext
                .getSharedPreferences(VOICE_PREFS_NAME, Context.MODE_PRIVATE)
                .getBoolean(PREF_ARMED_BY_USER, false)

        fun showOrUpdateOverlay(
            context: Context,
            state: String,
            text: String,
            autoHideMs: Long? = null,
        ): Boolean = WakeOverlayController.get(context.applicationContext).showOrUpdate(state, text, autoHideMs)

        fun hideOverlay(context: Context) {
            WakeOverlayController.get(context.applicationContext).hide()
        }

        fun showRearmNotification(context: Context, reason: String) {
            val appContext = context.applicationContext
            val manager = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val channel = NotificationChannel(
                    REARM_CHANNEL_ID,
                    "NORYX re-arm alerts",
                    NotificationManager.IMPORTANCE_HIGH,
                ).apply {
                    description = "Alerts when voice activation stopped unexpectedly."
                    setShowBadge(true)
                }
                manager.createNotificationChannel(channel)
            }
            val openIntent = Intent(appContext, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val openPending = PendingIntent.getActivity(
                appContext,
                6406,
                openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val cleanReason = reason.replace('\r', ' ').replace('\n', ' ').trim().take(120)
                .ifEmpty { "Microphone capture stopped unexpectedly." }
            val notification = NotificationCompat.Builder(appContext, REARM_CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_stat_noryx)
                .setContentTitle("NORYX stopped — Tap to re-arm")
                .setContentText(cleanReason)
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setAutoCancel(true)
                .setContentIntent(openPending)
                .build()
            runCatching { manager.notify(REARM_NOTIFICATION_ID, notification) }
            Log.i(DIAG_TAG, "rearm notification posted id=$REARM_NOTIFICATION_ID")
        }

        fun cancelRearmNotification(context: Context) {
            val manager = context.applicationContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            runCatching { manager.cancel(REARM_NOTIFICATION_ID) }
        }

        fun hasActiveCapture(): Boolean = synchronized(processReaderLock) {
            processReaderReservation?.thread?.isAlive == true
        }

        fun updateArmedStatusNotification(context: Context, title: String, text: String) {
            val active = synchronized(processReaderLock) { processReaderReservation?.owner } ?: return
            active.mainHandler.post {
                if (!active.running) return@post
                runCatching {
                    val manager = active.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                    manager.notify(NOTIFICATION_ID, active.buildNotification(title = title, text = text))
                }
            }
        }

        fun registerStartRequest(captureId: String) {
            synchronized(stoppedAckLock) {
                latestRequestedCaptureId = captureId
                cancelledCaptureIds.remove(captureId)
                publishedStoppedIds.remove(captureId)
            }
        }

        fun clearStartRequest(captureId: String) {
            synchronized(stoppedAckLock) {
                if (latestRequestedCaptureId == captureId) latestRequestedCaptureId = null
            }
        }

        /**
         * EventChannel detachment and Activity teardown must stop an active
         * reader without destroying its foreground Service before the reader
         * exits. The latest ID also covers startForegroundService requests
         * which Android has not delivered to onStartCommand yet.
         */
        fun requestStopForConsumerDetached(context: Context) {
            val reservation = synchronized(processReaderLock) { processReaderReservation }
            val ownerId = reservation?.ownerCaptureId
            val pendingId = synchronized(stoppedAckLock) { latestRequestedCaptureId }
            listOfNotNull(ownerId, pendingId).distinct().forEach(::markCaptureCancelled)
            val owner = reservation?.owner
            if (owner != null) {
                owner.requestUserStop()
            } else {
                // No reader owns the microphone. Settle the pending request
                // before stopService can cancel a not-yet-delivered START. A
                // late start intent is still rejected by the cancellation set.
                pendingId?.let(::emitStoppedIdOnce)
                context.stopService(Intent(context, VoiceCaptureService::class.java))
            }
        }

        fun requestStop(context: Context, captureId: String) {
            // Register the caller's session ID against the actual process-wide
            // reader before requesting shutdown. Keep its foreground Service
            // alive until the exact reader thread has exited; this does not
            // create or restart a background Service.
            markCaptureCancelled(captureId)
            hasProcessReaderReservation()
            var attached = registerPendingCaptureAck(captureId)
            if (!attached && hasProcessReaderReservation()) {
                // Close the race where a Service published its startup lease
                // just after the first sweep but before the pending-ID insert.
                attached = registerPendingCaptureAck(captureId)
            }
            if (attached) {
                // If the reader exited between the previous sweep and the
                // registration, this second sweep publishes the just-added ID.
                hasProcessReaderReservation()
                // Keep the microphone foreground service alive until its exact
                // reader exits. Destroying the Service here could remove the
                // visible foreground notification while an OEM AudioRecord
                // driver is still returning from a blocking read.
                val owner = synchronized(processReaderLock) { processReaderReservation?.owner }
                if (owner != null) {
                    owner.requestUserStop()
                } else {
                    // The lease may have exited during the sweep above. Its
                    // STOPPED event has already been published; now it is safe
                    // to remove any still-started Service instance.
                    context.stopService(Intent(context, VoiceCaptureService::class.java))
                }
            } else {
                // There was no process-wide reader at the atomic registration
                // point. This is an acknowledgement for this stop request only;
                // any later session has a different ID and is ignored by Dart.
                emitStoppedIdOnce(captureId)
                // The cancellation tombstone makes a not-yet-delivered START
                // harmless before the Service is stopped.
                context.stopService(Intent(context, VoiceCaptureService::class.java))
            }
        }
    }

    @Volatile private var running = false
    @Volatile private var recorder: AudioRecord? = null
    @Volatile private var captureThread: Thread? = null
    private val recorderLock = Any()
    private val wakeLockLock = Any()
    private var wakeLock: PowerManager.WakeLock? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val wakeLockRenewRunnable = object : Runnable {
        override fun run() {
            if (!running) return
            synchronized(wakeLockLock) {
                val wl = wakeLock ?: return
                if (!running) return
                runCatching { wl.acquire(WAKE_LOCK_TIMEOUT_MS) }
            }
            mainHandler.postDelayed(this, WAKE_LOCK_RENEW_INTERVAL_MS)
        }
    }
    private var recorderReleased = false
    private var recorderFinalizing = false
    @Volatile private var recorderStopCompletion: CountDownLatch? = null
    private var sequence = 0L
    @Volatile private var stoppedEventEmitted = false
    @Volatile private var captureId: String? = null
    @Volatile private var suppressStoppedAcknowledgement = false
    @Volatile private var stopServiceAfterReaderExitRequested = false
    @Volatile private var explicitUserStopRequested = false

    private fun emitCaptureEvent(event: Map<String, Any>, eventCaptureId: String? = captureId) {
        if (event["type"] == "error") {
            Log.i(DIAG_TAG, "error code=${event["code"] ?: "UNKNOWN"}")
        }
        val tagged = HashMap(event)
        eventCaptureId?.let { tagged["captureId"] = it }
        VoiceAudioStream.emit(tagged)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                val requestedCaptureId = intent.getStringExtra(EXTRA_CAPTURE_ID)
                if (requestedCaptureId.isNullOrBlank()) {
                    emitCaptureEvent(mapOf(
                        "type" to "error",
                        "code" to "CAPTURE_ID_REQUIRED",
                        "message" to "Voice capture requests must carry a session identifier."
                    ), null)
                    suppressStoppedAcknowledgement = true
                    stopSelf(startId)
                } else if (isCaptureCancelled(requestedCaptureId)) {
                    // A Stop can arrive after startForegroundService() returns
                    // but before Android delivers this start intent. Remember
                    // the cancelled ID so a late ACTION_START cannot open the
                    // microphone after Dart has already received STOPPED.
                    captureId = requestedCaptureId
                    suppressStoppedAcknowledgement = false
                    emitStoppedIdOnce(requestedCaptureId)
                    stopSelf(startId)
                } else if (stopServiceAfterReaderExitRequested) {
                    // Sweep a reader whose exit watcher could not be created
                    // before attaching this request. Otherwise a dead lease
                    // could retain the new request forever and block re-arm.
                    hasProcessReaderReservation()
                    // Do not admit a replacement capture into a Service that
                    // is draining a prior reader. Attach the request to the
                    // old lease so it receives a terminal acknowledgement.
                    markCaptureCancelled(requestedCaptureId)
                    val attached = registerPendingCaptureAck(requestedCaptureId)
                    emitCaptureEvent(mapOf(
                        "type" to "error",
                        "code" to "CAPTURE_STOP_IN_PROGRESS",
                        "message" to "The previous microphone reader is still stopping. Re-arm after the stop acknowledgement."
                    ), requestedCaptureId)
                    if (!attached) {
                        emitStoppedIdOnce(requestedCaptureId)
                        onProcessReaderLeaseReleased(captureThread)
                    }
                } else if (running || captureThread?.isAlive == true || recorder != null) {
                    // A second start command can be delivered to the same
                    // Android Service instance. Keep the active reader's ID
                    // unchanged, but register the rejected request for a
                    // correlated STOPPED acknowledgement after that reader exits.
                    registerPendingCaptureAck(requestedCaptureId)
                    emitCaptureEvent(mapOf(
                        "type" to "error",
                        "code" to "CAPTURE_ALREADY_ACTIVE",
                        "message" to "A microphone capture session is already active."
                    ), requestedCaptureId)
                } else if (hasProcessReaderReservation()) {
                    // Another Service instance still owns a reader. It will
                    // publish this request's STOPPED acknowledgement only
                    // after its AudioRecord thread has actually exited.
                    captureId = requestedCaptureId
                    suppressStoppedAcknowledgement = true
                    val attached = registerPendingCaptureAck(requestedCaptureId)
                    emitCaptureEvent(mapOf(
                        "type" to "error",
                        "code" to "PREVIOUS_CAPTURE_STOP_UNCONFIRMED",
                        "message" to "The previous microphone reader has not exited. No new reader was started."
                    ))
                    if (!attached) emitStoppedForCaptureId(requestedCaptureId)
                    stopSelf(startId)
                } else {
                    captureId = requestedCaptureId
                    suppressStoppedAcknowledgement = false
                    startCapture()
                }
            }
            ACTION_STOP -> {
                Log.i(DIAG_TAG, "onStartCommand ACTION_STOP")
                requestUserStop()
            }
            ACTION_UPDATE_OVERLAY -> {
                val state = intent.getStringExtra(EXTRA_OVERLAY_STATE)?.trim().orEmpty().ifEmpty { "listening" }
                val text = intent.getStringExtra(EXTRA_OVERLAY_TEXT).orEmpty()
                val autoHideMs = if (intent.hasExtra(EXTRA_OVERLAY_AUTO_HIDE_MS)) {
                    intent.getLongExtra(EXTRA_OVERLAY_AUTO_HIDE_MS, 15_000L)
                } else {
                    null
                }
                showOrUpdateOverlay(this, state, text, autoHideMs)
            }
            else -> {
                stopCapture()
                stopSelf(startId)
            }
        }
        return START_NOT_STICKY
    }

    /**
     * User-requested shutdown keeps the microphone foreground notification
     * visible until the capture owner has exited and the process lease is
     * released. Repeated Stop requests remain useful for retrying a failed
     * off-main AudioRecord.stop() dispatch.
     */
    private fun requestUserStop() {
        explicitUserStopRequested = true
        stopServiceAfterReaderExitRequested = true
        updateStoppingNotification()
        stopCapture()
        val reader = captureThread
        if (reader == null || !reader.isAlive) {
            if (reader != null) completeProcessReader(reader) else releaseProcessReader(this)
            onProcessReaderLeaseReleased(reader)
        }
    }

    private fun onProcessReaderLeaseReleased(reader: Thread?) {
        mainHandler.post {
            if (!stopServiceAfterReaderExitRequested) return@post
            if (reader != null && reader.isAlive) return@post
            val current = captureThread
            if (current?.isAlive == true) return@post
            val reservationStillOwnsLiveReader = synchronized(processReaderLock) {
                val reservation = processReaderReservation
                reservation?.owner === this && reservation.thread?.isAlive == true
            }
            if (reservationStillOwnsLiveReader) return@post
            if (current != null) captureThread = null
            releaseCaptureWakeLock()
            stopForeground(STOP_FOREGROUND_REMOVE)
            runCatching {
                val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                manager.cancel(NOTIFICATION_ID)
            }
            Log.i(DIAG_TAG, "service stopped cleanly explicitUser=$explicitUserStopRequested")
            stopSelf()
        }
    }

    private fun updateStoppingNotification() {
        try {
            val notification = buildNotification(
                title = "NORYX is stopping",
                text = "Waiting for microphone capture to stop safely."
            )
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.notify(NOTIFICATION_ID, notification)
        } catch (_: Exception) {
            // Keep the foreground service alive even if a vendor notification
            // update fails. Android's existing foreground notification remains.
        }
    }

    private class AudioCaptureFailure(
        val eventCode: String,
        message: String,
        cause: Throwable? = null,
    ) : Exception(message, cause)

    /**
     * Runs only lightweight service/notification work on the Service main
     * thread. The capture owner performs configuration, construction, start,
     * read and guarded release. Stop attempts use a separate daemon; the owner
     * may retry stop after that daemon settles. No hardware call runs on main.
     */
    private fun startCapture() {
        if (running) return
        if (captureThread?.isAlive == true || recorder != null || hasProcessReaderReservation()) {
            suppressStoppedAcknowledgement = true
            val attached = registerPendingCaptureAck(captureId.orEmpty())
            val processReaderStillActive = hasProcessReaderReservation()
            emitCaptureEvent(mapOf(
                "type" to "error",
                "code" to "PREVIOUS_CAPTURE_STOP_UNCONFIRMED",
                "message" to "The previous microphone reader has not exited. No new reader was started."
            ))
            if (!attached && !processReaderStillActive) emitStoppedOnce()
            stopSelf()
            return
        }
        stoppedEventEmitted = false
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            emitCaptureEvent(mapOf("type" to "error", "code" to "MIC_PERMISSION_REQUIRED"))
            stopSelf()
            return
        }
        try {
            createNotificationChannel()
            val notification = buildNotification()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (error: Exception) {
            emitCaptureEvent(mapOf("type" to "error", "code" to "FOREGROUND_START_FAILED", "message" to (error.message ?: "Unknown error")))
            stopSelf()
            return
        }

        // Create the worker before reserving the microphone. The process-wide
        // reservation is published with its owning Thread in one operation, so
        // even a Service recreation during this startup phase can identify the
        // exact worker that must exit before another recorder is admitted.
        val worker = Thread({ captureWorkerLoop() }, "NORYX-AudioCapture")
        if (!reserveProcessReader(this, worker)) {
            suppressStoppedAcknowledgement = true
            val attached = registerPendingCaptureAck(captureId.orEmpty())
            val processReaderStillActive = hasProcessReaderReservation()
            emitCaptureEvent(mapOf(
                "type" to "error",
                "code" to "PROCESS_CAPTURE_ALREADY_ACTIVE",
                "message" to "Another NORYX microphone startup or reader is still active. No second recorder was opened."
            ))
            if (!attached && !processReaderStillActive) emitStoppedOnce()
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return
        }

        running = true
        explicitUserStopRequested = false
        sequence = 0L
        captureThread = worker
        cancelRearmNotification(this)
        synchronized(recorderLock) {
            recorderFinalizing = false
            recorderStopCompletion = null
        }

        emitCaptureEvent(mapOf("type" to "status", "status" to "starting", "sampleRate" to SAMPLE_RATE))
        acquireCaptureWakeLock()
        try {
            worker.start()
            markProcessReaderStarted(worker)
        } catch (error: Exception) {
            running = false
            releaseCaptureWakeLock()
            if (captureThread === worker) captureThread = null
            emitCaptureEvent(mapOf("type" to "error", "code" to "AUDIO_THREAD_START_FAILED", "message" to (error.message ?: "Unknown error")))
            releaseProcessReader(this)
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
    }

    /**
     * One background thread owns initialization and the blocking read loop.
     * This avoids AudioRecord hardware calls on Android's Service main thread
     * and makes startup cancellation observable before/after each stage.
     */
    private fun captureWorkerLoop() {
        var audioRecord: AudioRecord? = null
        var stopServiceAfterExit = false
        var unexpectedStopCode: String? = null
        val workerThread = Thread.currentThread()
        try {
            if (!running) return

            val minimum = try {
                AudioRecord.getMinBufferSize(
                    SAMPLE_RATE,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT
                )
            } catch (error: Exception) {
                throw AudioCaptureFailure(
                    "AUDIO_BUFFER_QUERY_FAILED",
                    error.message ?: "Could not query the microphone buffer size.",
                    error,
                )
            }
            if (minimum <= 0) {
                throw AudioCaptureFailure(
                    "AUDIO_CONFIGURATION_UNAVAILABLE",
                    "The device does not expose a supported 16-kHz mono PCM16 recording configuration.",
                )
            }
            if (!running) return

            val created = try {
                AudioRecord.Builder()
                    .setAudioSource(MediaRecorder.AudioSource.VOICE_RECOGNITION)
                    .setAudioFormat(
                        AudioFormat.Builder()
                            .setSampleRate(SAMPLE_RATE)
                            .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .build()
                    )
                    .setBufferSizeInBytes(max(minimum, SAMPLES_PER_FRAME * 4))
                    .build()
            } catch (error: Exception) {
                throw AudioCaptureFailure(
                    "AUDIO_RECORDER_CREATE_FAILED",
                    error.message ?: "Could not create the microphone recorder.",
                    error,
                )
            }
            audioRecord = created
            synchronized(recorderLock) {
                recorder = created
                recorderReleased = false
                recorderFinalizing = false
                recorderStopCompletion = null
            }

            // Stop may arrive while getMinBufferSize() or build() is blocked.
            // Do not start recording after the user has already requested Stop.
            if (!running) return
            if (created.state != AudioRecord.STATE_INITIALIZED) {
                throw AudioCaptureFailure(
                    "AUDIO_RECORDER_NOT_INITIALIZED",
                    "Android did not initialize the microphone recorder.",
                )
            }
            if (!running) return

            try {
                created.startRecording()
            } catch (error: Exception) {
                throw AudioCaptureFailure(
                    "AUDIO_RECORDING_START_FAILED",
                    error.message ?: "Android could not start microphone capture.",
                    error,
                )
            }
            if (!running) return
            if (created.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                throw AudioCaptureFailure(
                    "AUDIO_RECORDING_START_FAILED",
                    "AudioRecord did not enter RECORDSTATE_RECORDING.",
                )
            }

            resetSessionDiagCounters()
            emitCaptureEvent(mapOf("type" to "status", "status" to "capturing", "sampleRate" to SAMPLE_RATE))
            val bufferBytes = max(minimum, SAMPLES_PER_FRAME * 4)
            Log.i(
                DIAG_TAG,
                "status=capturing sampleRate=$SAMPLE_RATE audioSource=$AUDIO_SOURCE_NAME minBuf=$minimum bufBytes=$bufferBytes activityResumed=$lastActivityResumed"
            )
            val shorts = ShortArray(SAMPLES_PER_FRAME)
            val bytes = ByteBuffer.allocate(SAMPLES_PER_FRAME * 2).order(ByteOrder.LITTLE_ENDIAN)
            var lastSummaryMs = SystemClock.elapsedRealtime()
            var windowSumSq = 0.0
            var windowSamples = 0L
            var windowPeak = 0.0
            var windowZeroFrames = 0L
            var haveFirstReading = false
            var lastSilencedState: Boolean? = null
            while (running) {
                val count = try {
                    created.read(shorts, 0, shorts.size, AudioRecord.READ_BLOCKING)
                } catch (error: Exception) {
                    if (running) {
                        throw AudioCaptureFailure(
                            "AUDIO_READ_FAILED",
                            error.message ?: "The microphone read operation failed.",
                            error,
                        )
                    }
                    break
                }
                if (!running) break
                if (count < 0) {
                    throw AudioCaptureFailure(
                        "AUDIO_READ_ERROR",
                        "AudioRecord returned an error code: $count",
                    )
                }
                if (count == 0) continue
                bytes.clear()
                var frameSumSq = 0.0
                var frameMaxAbs = 0
                for (index in 0 until count) {
                    val sample = shorts[index]
                    bytes.putShort(sample)
                    val sInt = sample.toInt()
                    val sAbs = abs(sInt)
                    if (sAbs > frameMaxAbs) frameMaxAbs = sAbs
                    val norm = sInt / 32768.0
                    frameSumSq += norm * norm
                }
                val framePeak = frameMaxAbs / 32768.0
                diagFramesRead.incrementAndGet()
                if (frameMaxAbs == 0) {
                    diagZeroFrames.incrementAndGet()
                    windowZeroFrames++
                }
                windowSumSq += frameSumSq
                windowSamples += count
                if (framePeak > windowPeak) windowPeak = framePeak
                if (!haveFirstReading) {
                    haveFirstReading = true
                    val firstRms = sqrt(frameSumSq / count)
                    diagRmsBits.set(java.lang.Double.doubleToRawLongBits(firstRms))
                    diagPeakBits.set(java.lang.Double.doubleToRawLongBits(framePeak))
                }
                val nowMs = SystemClock.elapsedRealtime()
                if (nowMs - lastSummaryMs >= DIAG_SUMMARY_INTERVAL_MS) {
                    val windowRms = if (windowSamples > 0L) sqrt(windowSumSq / windowSamples) else 0.0
                    val silenced = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        runCatching { created.activeRecordingConfiguration?.isClientSilenced }.getOrNull()
                    } else {
                        null
                    }
                    if (silenced != lastSilencedState) {
                        Log.i(DIAG_TAG, "silenced transition $lastSilencedState -> $silenced framesRead=${diagFramesRead.get()}")
                        lastSilencedState = silenced
                    }
                    diagRmsBits.set(java.lang.Double.doubleToRawLongBits(windowRms))
                    diagPeakBits.set(java.lang.Double.doubleToRawLongBits(windowPeak))
                    diagIsClientSilenced.set(silenced)
                    Log.i(
                        DIAG_TAG,
                        "mic2s framesRead=${diagFramesRead.get()} rms=${String.format(Locale.US, "%.5f", windowRms)} peak=${String.format(Locale.US, "%.5f", windowPeak)} zeroFrames=${diagZeroFrames.get()} winZero=$windowZeroFrames audioSource=$AUDIO_SOURCE_NAME isClientSilenced=$silenced overflowCount=${VoiceAudioStream.getOverflowCount()} droppedNoSink=${VoiceAudioStream.getDroppedNoSink()} activityResumed=$lastActivityResumed"
                    )
                    lastSummaryMs = nowMs
                    windowSumSq = 0.0
                    windowSamples = 0L
                    windowPeak = 0.0
                    windowZeroFrames = 0L
                }
                val payload = ByteArray(bytes.position())
                bytes.flip()
                bytes.get(payload)
                emitCaptureEvent(mapOf(
                    "type" to "audio",
                    "sequence" to sequence++,
                    "sampleRate" to SAMPLE_RATE,
                    "pcm16" to payload
                ))
            }
        } catch (error: Exception) {
            if (running) {
                val code = (error as? AudioCaptureFailure)?.eventCode ?: "AUDIO_CAPTURE_FAILED"
                unexpectedStopCode = code
                emitCaptureEvent(mapOf(
                    "type" to "error",
                    "code" to code,
                    "message" to (error.message ?: "Unknown audio capture error"),
                ))
                stopServiceAfterExit = true
            }
            running = false
        } finally {
            // An Error or other non-Exception throwable can bypass the catch
            // block while running is still true. Treat that as an unexpected
            // terminal failure and keep the foreground Service visible until
            // the reader owner has completed its release/exit sequence.
            if (running) {
                stopServiceAfterExit = true
                if (unexpectedStopCode == null) unexpectedStopCode = "AUDIO_CAPTURE_TERMINATED"
                running = false
            }
            if (stopServiceAfterExit && !explicitUserStopRequested && getArmedPref(this)) {
                showRearmNotification(this, "Capture stopped (${unexpectedStopCode ?: "unexpected"}). Tap to re-arm.")
            }
            try {
                // If an off-main stop worker was successfully dispatched, wait
                // for AudioRecord.stop() to finish before the capture owner
                // attempts release. If dispatch failed, this owner retries stop
                // after read returns. A stuck OEM driver keeps the lease and
                // withholds STOPPED rather than claiming successful shutdown.
                val stopCompletion = synchronized(recorderLock) {
                    recorderFinalizing = true
                    recorderStopCompletion
                }
                if (stopCompletion != null) {
                    var interrupted = false
                    while (true) {
                        try {
                            stopCompletion.await()
                            break
                        } catch (_: InterruptedException) {
                            interrupted = true
                        }
                    }
                    if (interrupted) workerThread.interrupt()
                }

                audioRecord?.let { target ->
                    try {
                        if (target.recordingState == AudioRecord.RECORDSTATE_RECORDING) target.stop()
                    } catch (_: Exception) {
                        // Vendor stop errors do not permit a false positive ACK.
                    }
                }
            } finally {
                // Even a non-Exception failure while inspecting/stopping the
                // recorder must not skip the one guarded release attempt.
                try {
                    audioRecord?.let(::releaseRecorderOnce)
                } finally {
                    try {
                        audioRecord?.let { target ->
                            synchronized(recorderLock) {
                                if (recorder === target) recorder = null
                            }
                        }
                        running = false
                        if (stopServiceAfterExit) {
                            // Do not remove the foreground notification until
                            // the exact reader is confirmed dead by the watcher.
                            stopServiceAfterReaderExitRequested = true
                            updateStoppingNotification()
                        }
                    } finally {
                        // Release partial wake lock as soon as the capture worker
                        // exits so the device can sleep normally when disarmed.
                        releaseCaptureWakeLock()
                        // Even a failure while updating notification state must
                        // not prevent the off-main reader-exit watcher dispatch.
                        scheduleReaderExitAcknowledgement(workerThread)
                    }
                }
            }
        }
    }

    private fun scheduleReaderExitAcknowledgement(reader: Thread) {
        try {
            Thread({
                var interrupted = false
                while (reader.isAlive) {
                    try {
                        reader.join()
                    } catch (_: InterruptedException) {
                        interrupted = true
                    }
                }
                synchronized(recorderLock) {
                    if (captureThread === reader) captureThread = null
                }
                completeProcessReader(reader)
                if (interrupted) Thread.currentThread().interrupt()
            }, "NORYX-AudioStopAck").apply {
                // The waiter must never keep the app process alive by itself.
                isDaemon = true
                start()
            }
        } catch (_: Exception) {
            // Keep the process-wide lease. A later start/stop sweep may clear it
            // only after Thread.isAlive becomes false; uncertainty is safer than
            // publishing a premature STOPPED event.
        }
    }

    private fun releaseRecorderOnce(target: AudioRecord?) {
        if (target == null) return
        val shouldRelease = synchronized(recorderLock) {
            if (recorder !== target || recorderReleased) {
                false
            } else {
                recorderReleased = true
                true
            }
        }
        if (shouldRelease) {
            try { target.release() } catch (_: Exception) {
                // Releasing is best-effort but the release attempt is never duplicated.
            }
        }
    }

    private fun requestRecorderStopOffMain(target: AudioRecord, completion: CountDownLatch) {
        try {
            if (target.recordingState == AudioRecord.RECORDSTATE_RECORDING) target.stop()
        } catch (_: Exception) {
            // The capture owner still performs the single release attempt. A
            // failed stop call is not treated as proof that the reader exited.
        } finally {
            completion.countDown()
        }
    }

    private fun stopCapture() {
        running = false
        val current = recorder
        val thread = captureThread

        if (thread?.isAlive == true) {
            // Hardware calls stay off the Service main thread. The stop worker
            // only interrupts READ_BLOCKING; the capture-owner thread waits for
            // that operation and performs the one release attempt in finally.
            if (current != null) {
                val completion = synchronized(recorderLock) {
                    val previousStopStillRunning =
                        recorderStopCompletion?.count?.let { it > 0L } == true
                    if (recorderFinalizing || previousStopStillRunning) {
                        null
                    } else {
                        // A completed stop() call is not proof that an OEM
                        // driver unblocked read(). While the capture owner is
                        // still in its read loop, a later explicit Stop may
                        // dispatch another off-main stop attempt.
                        CountDownLatch(1).also { recorderStopCompletion = it }
                    }
                }
                if (completion != null) {
                    try {
                        Thread({ requestRecorderStopOffMain(current, completion) }, "NORYX-AudioStop").apply {
                            isDaemon = true
                            start()
                        }
                    } catch (error: Exception) {
                        // A failed dispatch is retryable. Clear the latch so the
                        // capture owner can perform stop/release after read
                        // returns; if OEM read remains blocked, a later explicit
                        // Stop can dispatch another worker. Never call AudioRecord
                        // from this main-thread fallback.
                        synchronized(recorderLock) {
                            if (recorder === current && recorderStopCompletion === completion) {
                                recorderStopCompletion = null
                            }
                        }
                        // A capture worker may already have entered finally and
                        // captured this latch. Release it even when Thread.start
                        // failed so the owning worker can perform cleanup itself.
                        completion.countDown()
                        emitCaptureEvent(mapOf(
                            "type" to "error",
                            "code" to "AUDIO_STOP_DISPATCH_FAILED",
                            "message" to (error.message ?: "Could not create the off-main audio stop worker.")
                        ))
                    }
                }
            }
            // If AudioRecord is still being constructed, running=false is
            // observed by the worker immediately after construction. A live
            // reader/startup worker always owns the terminal acknowledgement.
            return
        }

        synchronized(recorderLock) {
            if (thread != null && captureThread === thread) captureThread = null
        }
        if (thread != null) {
            // The worker's finally block has already attempted release before
            // the Thread can become dead. Never release AudioRecord on main.
            completeProcessReader(thread)
        } else {
            // Covers failures before a capture worker was attached. A Service
            // rejected because another process-wide reader is active must not
            // acknowledge its own session early.
            if (current != null) {
                emitCaptureEvent(mapOf(
                    "type" to "error",
                    "code" to "AUDIO_READER_STATE_INCONSISTENT",
                    "message" to "Recorder state exists without its owning capture worker; stop acknowledgement withheld."
                ))
                return
            }
            releaseProcessReader(this)
            if (!suppressStoppedAcknowledgement) emitStoppedOnce()
        }
    }

    private fun emitStoppedForCaptureId(id: String) {
        if (captureId == id) stoppedEventEmitted = true
        emitStoppedIdOnce(id)
    }

    @Synchronized
    private fun emitStoppedOnce() {
        if (stoppedEventEmitted) return
        stoppedEventEmitted = true
        captureId?.let { emitStoppedIdOnce(it) }
    }

    private fun acquireCaptureWakeLock() {
        synchronized(wakeLockLock) {
            val powerManager = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            val wl = wakeLock ?: powerManager
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "noryx:VoiceCaptureLock")
                .apply { setReferenceCounted(false) }
                .also { wakeLock = it }
            runCatching { wl.acquire(WAKE_LOCK_TIMEOUT_MS) }
            mainHandler.removeCallbacks(wakeLockRenewRunnable)
            mainHandler.postDelayed(wakeLockRenewRunnable, WAKE_LOCK_RENEW_INTERVAL_MS)
        }
    }

    private fun releaseCaptureWakeLock() {
        synchronized(wakeLockLock) {
            mainHandler.removeCallbacks(wakeLockRenewRunnable)
            val wl = wakeLock
            wakeLock = null
            if (wl != null && wl.isHeld) {
                runCatching { wl.release() }
            }
        }
    }

    override fun onDestroy() {
        Log.i(DIAG_TAG, "VoiceCaptureService onDestroy explicitUser=$explicitUserStopRequested running=$running")
        stopCapture()
        hideOverlay(this)
        if (captureThread?.isAlive != true) {
            releaseCaptureWakeLock()
        }
        // Startup failures have no reader to perform final cleanup; stopCapture
        // acknowledges them. A live reader emits its own ack only after exit.
        super.onDestroy()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channel = NotificationChannel(
            CHANNEL_ID,
            "NORYX voice activation",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Visible status while NORYX is explicitly armed for its local wake phrase."
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(
        title: String = "NORYX is armed",
        text: String = "Local wake-word detection is active. Microphone is in use.",
    ): Notification {
        val stopIntent = Intent(this, VoiceCaptureService::class.java).setAction(ACTION_STOP)
        val stopPending = PendingIntent.getService(
            this,
            6302,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openPending = PendingIntent.getActivity(
            this,
            6303,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_noryx)
            .setContentTitle(title)
            .setContentText(text)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setOngoing(true)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .setContentIntent(openPending)
            .addAction(android.R.drawable.ic_media_pause, "Stop", stopPending)
            .build()
    }
}
