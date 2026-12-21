package com.noryx.mobile

import android.accessibilityservice.AccessibilityService
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

class NoryxAccessibilityService : AccessibilityService() {
    companion object {
        @Volatile var instance: NoryxAccessibilityService? = null
            private set
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // No screen contents are written to the runtime journal or uploaded.
    }

    override fun onInterrupt() {}

    fun readVisibleText(): String {
        val root = rootInActiveWindow ?: return ""
        val output = StringBuilder()
        collectText(root, output, 0)
        return output.toString().take(10000)
    }

    private fun collectText(node: AccessibilityNodeInfo?, output: StringBuilder, depth: Int) {
        if (node == null || depth > 40 || output.length >= 10000) return
        if (!node.isPassword) {
            val text = node.text?.toString()?.trim().orEmpty()
            val description = node.contentDescription?.toString()?.trim().orEmpty()
            if (text.isNotEmpty()) output.append(text).append('\n')
            if (description.isNotEmpty() && description != text) output.append(description).append('\n')
        }
        for (index in 0 until node.childCount) collectText(node.getChild(index), output, depth + 1)
    }

    fun performNoryxAction(action: String, targetText: String?): Boolean {
        return when (action) {
            "back" -> performGlobalAction(GLOBAL_ACTION_BACK)
            "home" -> performGlobalAction(GLOBAL_ACTION_HOME)
            "recents" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
            "click_text" -> {
                val target = targetText?.trim().orEmpty()
                if (target.isEmpty()) false else clickMatchingText(rootInActiveWindow, target, 0)
            }
            else -> false
        }
    }

    private fun clickMatchingText(node: AccessibilityNodeInfo?, target: String, depth: Int): Boolean {
        if (node == null || depth > 30) return false
        if (!node.isPassword) {
            val text = node.text?.toString()?.trim().orEmpty()
            val description = node.contentDescription?.toString()?.trim().orEmpty()
            if ((text.equals(target, ignoreCase = true) || description.equals(target, ignoreCase = true)) && node.isClickable) {
                return node.performAction(AccessibilityNodeInfo.ACTION_CLICK)
            }
        }
        for (index in 0 until node.childCount) {
            if (clickMatchingText(node.getChild(index), target, depth + 1)) return true
        }
        return false
    }
}
