package com.noryx.mobile

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugins.GeneratedPluginRegistrant

/**
 * Owns the single process-wide FlutterEngine cached under [ENGINE_ID].
 * Prevents Activity recreation / swipe-from-Recents from tearing down Dart KWS
 * or creating a second competing engine when [NoryxVoiceInteractionService] runs.
 */
object NoryxEngineHolder {
    const val ENGINE_ID = "noryx_main_engine"
    private const val TAG = "NORYX-VOICE"
    private val lock = Any()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun getExisting(): FlutterEngine? = FlutterEngineCache.getInstance().get(ENGINE_ID)

    fun isAlive(): Boolean = getExisting() != null

    /**
     * Returns the cached engine, creating and starting it ONCE on the main thread.
     * Passing `automaticallyRegisterPlugins = false` and calling
     * [GeneratedPluginRegistrant.registerWith] explicitly guarantees plugins are
     * registered exactly once.
     */
    fun getOrCreate(context: Context): FlutterEngine {
        getExisting()?.let { return it }
        val appContext = context.applicationContext
        if (Looper.myLooper() != Looper.getMainLooper()) {
            var created: FlutterEngine? = null
            val latch = java.util.concurrent.CountDownLatch(1)
            mainHandler.post {
                try {
                    created = getOrCreateOnMain(appContext)
                } finally {
                    latch.countDown()
                }
            }
            latch.await()
            return created ?: error("Failed to initialize cached FlutterEngine")
        }
        return getOrCreateOnMain(appContext)
    }

    private fun getOrCreateOnMain(appContext: Context): FlutterEngine {
        synchronized(lock) {
            getExisting()?.let { return it }
            val loader = FlutterInjector.instance().flutterLoader()
            if (!loader.initialized()) {
                loader.startInitialization(appContext)
                loader.ensureInitializationComplete(appContext, null)
            }
            val engine = FlutterEngine(appContext, null, false)
            GeneratedPluginRegistrant.registerWith(engine)
            NoryxVoiceChannelHost.get(appContext).attachEngine(engine)
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint.createDefault()
            )
            FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
            Log.i(TAG, "NoryxEngineHolder created cached engine id=$ENGINE_ID")
            return engine
        }
    }
}
