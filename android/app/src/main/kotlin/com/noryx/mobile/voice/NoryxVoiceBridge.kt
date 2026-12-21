package com.noryx.mobile.voice

import android.Manifest
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Flutter plugin for the native microphone service. Start is rejected unless
 * the attached Activity currently owns window focus and RECORD_AUDIO exists.
 */
class NoryxVoiceBridge : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private var appContext: Context? = null
    private var activity: Activity? = null
    private var methods: MethodChannel? = null
    private var events: EventChannel? = null
    private var eventSink: EventChannel.EventSink? = null
    private var receiverRegistered = false

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, "com.noryx.mobile/voice").also {
            it.setMethodCallHandler(this)
        }
        events = EventChannel(binding.binaryMessenger, "com.noryx.mobile/voice_events").also {
            it.setStreamHandler(this)
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val context = appContext ?: return result.error("DETACHED", "NORYX plugin is detached", null)
        when (call.method) {
            "start" -> {
                val current = activity
                if (current == null || current.isFinishing || !current.hasWindowFocus()) {
                    return result.error("NOT_VISIBLE", "Start listening from the visible NORYX screen", null)
                }
                if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                    return result.error("PERMISSION_REQUIRED", "RECORD_AUDIO permission has not been granted", null)
                }
                val intent = Intent(context, NoryxVoiceForegroundService::class.java)
                    .setAction(NoryxVoiceForegroundService.ACTION_START)
                try {
                    ContextCompat.startForegroundService(context, intent)
                    result.success(true)
                } catch (failure: Throwable) {
                    result.error("START_FAILED", failure.javaClass.simpleName, null)
                }
            }
            "stop" -> {
                // stopService dispatches onDestroy(), which tears down AudioRecord
                // and unloads the native speech handles without starting a new service.
                val stopped = context.stopService(
                    Intent(context, NoryxVoiceForegroundService::class.java)
                )
                result.success(stopped)
            }
            "status" -> {
                val status = context.getSharedPreferences(NoryxVoiceForegroundService.PREFS, Context.MODE_PRIVATE)
                    .getString(NoryxVoiceForegroundService.STATUS_KEY, "stopped")
                result.success(status)
            }
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        val context = appContext ?: return
        eventSink = events
        if (receiverRegistered) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                eventSink?.success(intent?.getStringExtra(NoryxVoiceForegroundService.EXTRA_STATUS))
            }
        }
        statusReceiver = receiver
        val filter = IntentFilter(NoryxVoiceForegroundService.ACTION_STATUS_CHANGED)
        if (Build.VERSION.SDK_INT >= 33) {
            context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            context.registerReceiver(receiver, filter)
        }
        receiverRegistered = true
    }

    override fun onCancel(arguments: Any?) {
        unregisterStatusReceiver()
        eventSink = null
    }

    private var statusReceiver: BroadcastReceiver? = null

    private fun unregisterStatusReceiver() {
        val context = appContext ?: return
        val receiver = statusReceiver ?: return
        runCatching { context.unregisterReceiver(receiver) }
        statusReceiver = null
        receiverRegistered = false
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        unregisterStatusReceiver()
        methods?.setMethodCallHandler(null)
        events?.setStreamHandler(null)
        methods = null
        events = null
        activity = null
        appContext = null
    }
}
