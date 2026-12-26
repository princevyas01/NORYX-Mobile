package com.noryx.mobile

import android.content.Context
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.TextUtils
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView

/**
 * Compact bottom floating pill overlay owned by [VoiceCaptureService].
 * Uses TYPE_APPLICATION_OVERLAY with non-focusable, non-touch-modal flags so
 * it never hijacks focus or replaces the active app screen.
 */
class WakeOverlayController private constructor(context: Context) {
    private val appContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val windowManager = appContext.getSystemService(Context.WINDOW_SERVICE) as WindowManager

    private var rootView: LinearLayout? = null
    private var dotView: View? = null
    private var titleView: TextView? = null
    private var subtitleView: TextView? = null
    private var attached = false

    @Volatile var onCancel: (() -> Unit)? = null

    private val autoHideRunnable = Runnable {
        Log.i(TAG, "overlay auto-hide fired")
        hideInternal()
    }

    companion object {
        private const val TAG = "NORYX-VOICE"
        private const val DEFAULT_AUTO_HIDE_MS = 15_000L
        private const val MIN_AUTO_HIDE_MS = 500L
        private const val MAX_AUTO_HIDE_MS = 60_000L

        @Volatile private var instance: WakeOverlayController? = null

        fun get(context: Context): WakeOverlayController {
            instance?.let { return it }
            return synchronized(this) {
                instance ?: WakeOverlayController(context.applicationContext).also { instance = it }
            }
        }
    }

    fun showOrUpdate(state: String, text: String, autoHideMs: Long? = null): Boolean {
        val canOverlay = Build.VERSION.SDK_INT < Build.VERSION_CODES.M ||
            runCatching { Settings.canDrawOverlays(appContext) }.getOrDefault(false)
        if (!canOverlay) {
            Log.i(TAG, "overlay skip: SYSTEM_ALERT_WINDOW not granted state=$state")
            return false
        }
        val normalizedState = state.trim().lowercase().ifEmpty { "listening" }
        val cleanText = text.replace('\r', ' ').replace('\n', ' ').trim().take(160)
        val hideDelay = (autoHideMs ?: DEFAULT_AUTO_HIDE_MS)
            .coerceIn(MIN_AUTO_HIDE_MS, MAX_AUTO_HIDE_MS)

        val updateBlock: () -> Unit = {
            ensureViews()
            applyState(normalizedState, cleanText)
            if (!attached) {
                val params = buildLayoutParams()
                val added = runCatching {
                    windowManager.addView(rootView, params)
                    true
                }.onFailure { err ->
                    Log.i(TAG, "overlay addView failed err=${err.javaClass.simpleName}")
                }.getOrDefault(false)
                attached = added
                if (added) {
                    Log.i(TAG, "overlay shown state=$normalizedState")
                }
            }
            mainHandler.removeCallbacks(autoHideRunnable)
            mainHandler.postDelayed(autoHideRunnable, hideDelay)
        }

        if (Looper.myLooper() == Looper.getMainLooper()) {
            updateBlock()
            return attached
        }
        val latch = java.util.concurrent.CountDownLatch(1)
        var result = false
        mainHandler.post {
            try {
                updateBlock()
                result = attached
            } finally {
                latch.countDown()
            }
        }
        val completed = runCatching {
            latch.await(500L, java.util.concurrent.TimeUnit.MILLISECONDS)
        }.getOrDefault(false)
        return if (completed) result else attached
    }

    fun hide() {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            hideInternal()
        } else {
            mainHandler.post { hideInternal() }
        }
    }

    private fun hideInternal() {
        mainHandler.removeCallbacks(autoHideRunnable)
        val view = rootView
        if (attached && view != null) {
            runCatching { windowManager.removeView(view) }
                .onFailure { err ->
                    Log.i(TAG, "overlay removeView failed err=${err.javaClass.simpleName}")
                }
            Log.i(TAG, "overlay hidden")
        }
        attached = false
    }

    private fun buildLayoutParams(): WindowManager.LayoutParams {
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }
        val flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
        val maxWidth = (appContext.resources.displayMetrics.widthPixels - dp(32)).coerceAtLeast(dp(220))
        return WindowManager.LayoutParams(
            maxWidth,
            WindowManager.LayoutParams.WRAP_CONTENT,
            type,
            flags,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
            y = dp(72)
        }
    }

    private fun ensureViews() {
        if (rootView != null) return
        val card = LinearLayout(appContext).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(14), dp(10), dp(10), dp(10))
            elevation = dp(10).toFloat()
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(24).toFloat()
                setColor(Color.parseColor("#EE121216"))
                setStroke(dp(1), Color.parseColor("#66F5B84B"))
            }
        }

        val dot = View(appContext).apply {
            layoutParams = LinearLayout.LayoutParams(dp(10), dp(10)).apply {
                marginEnd = dp(10)
            }
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#F5B84B"))
            }
        }

        val textCol = LinearLayout(appContext).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }

        val title = TextView(appContext).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            setTextColor(Color.parseColor("#F5B84B"))
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            text = "NORYX"
        }

        val subtitle = TextView(appContext).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            setTextColor(Color.parseColor("#F4F4F5"))
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            text = "Listening…"
        }

        val closeBtn = TextView(appContext).apply {
            text = "✕"
            contentDescription = "Close NORYX overlay"
            gravity = Gravity.CENTER
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setTextColor(Color.parseColor("#A1A1AA"))
            layoutParams = LinearLayout.LayoutParams(dp(34), dp(34)).apply {
                marginStart = dp(6)
            }
            setOnClickListener {
                Log.i(TAG, "overlay close clicked")
                hideInternal()
                onCancel?.invoke()
            }
        }

        textCol.addView(title)
        textCol.addView(subtitle)
        card.addView(dot)
        card.addView(textCol)
        card.addView(closeBtn)

        rootView = card
        dotView = dot
        titleView = title
        subtitleView = subtitle
    }

    private fun applyState(state: String, text: String) {
        val (label, accentHex, fallbackText) = when (state) {
            "loading" -> Triple("NORYX · Loading", "#94A3B8", "Preparing voice model…")
            "thinking" -> Triple("NORYX · Thinking", "#60A5FA", "Working on it…")
            "speaking" -> Triple("NORYX · Speaking", "#34D399", "Replying…")
            "error" -> Triple("NORYX · Error", "#F87171", "Something went wrong.")
            else -> Triple("NORYX · Listening", "#F5B84B", "Listening…")
        }
        val accent = Color.parseColor(accentHex)
        (dotView?.background as? GradientDrawable)?.setColor(accent)
        titleView?.text = label
        titleView?.setTextColor(accent)
        subtitleView?.text = text.ifEmpty { fallbackText }
        (rootView?.background as? GradientDrawable)?.setStroke(
            dp(1),
            Color.argb(102, Color.red(accent), Color.green(accent), Color.blue(accent)),
        )
    }

    private fun dp(value: Int): Int = TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP,
        value.toFloat(),
        appContext.resources.displayMetrics,
    ).toInt()
}
