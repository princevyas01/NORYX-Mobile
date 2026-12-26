package com.noryx.mobile

import android.accessibilityservice.AccessibilityService
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.text.InputType
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import java.util.Locale

class NoryxAccessibilityService : AccessibilityService() {
    sealed class UiActionOutcome {
        data class Ok(val message: String = "ok") : UiActionOutcome()
        data class Error(val code: String, val message: String) : UiActionOutcome()
    }

    private data class SnapshotNode(
        val node: AccessibilityNodeInfo,
        val role: String,
        val label: String,
        val isPassword: Boolean,
        val isSensitiveInput: Boolean,
    )

    companion object {
        @Volatile var instance: NoryxAccessibilityService? = null
            private set

        private const val MAX_TREE_NODES = 45
        private const val MAX_TREE_CHARS = 2500
        private const val MAX_LABEL_CHARS = 72
        private const val MAX_VISIT_NODES = 600
        private const val MAX_DEPTH = 35
        private const val MAX_TYPE_CHARS = 500
        private const val SNAPSHOT_TTL_MS = 15_000L

        private val SENSITIVE_INPUT_HINT_REGEX = Regex(
            """\b(password|passwd|passcode|passphrase|pin|mpin|otp|one[- ]time|cvv|cvc|csc|card\s*number|credit\s*card|debit\s*card|expiry|exp\.?\s*date|routing|ssn|aadhaar|aadhar|pan\s*number|secret|security\s*code)\b""",
            RegexOption.IGNORE_CASE,
        )

        private val CARD_NUMBER_VALUE_REGEX = Regex("""(?<!\d)(?:\d[ -]?){13,19}(?!\d)""")

        private val SAFE_DISMISS_EXACT = setOf(
            "cancel",
            "close",
            "dismiss",
            "skip",
            "later",
            "not now",
            "no thanks",
            "decline",
            "deny",
            "reject",
            "reject all",
            "don't allow",
            "dont allow",
            "do not allow",
            "back",
            "ok",
            "got it",
            "maybe later",
        )

        private val SENSITIVE_TAP_REGEX = Regex(
            """(?:\b(?:pay|payment|payments|upi|checkout|buy|purchase|order|book|booking|reserve|transfer|send|submit|reply|forward|post|publish|share|upload|delete|remove|erase|wipe|uninstall|reset|clear\s+all|make\s+public|cancel\s+all|confirm|install|grant|accept|permission|permissions|call|dial|ring)\b|(?<!don['’]t\s)(?<!dont\s)(?<!do\snot\s)\ballow\b|भुगतान|पेमेंट|भेजें|पाठवा|कॉल|डिलीट|हटाएं|हटाओ|ऑर्डर|अनुमति|परवानगी|(?:^|\s)पे(?:\s|$))""",
            RegexOption.IGNORE_CASE,
        )

        private val CONTROL_AND_BIDI_REGEX = Regex("""[\u0000-\u001F\u007F-\u009F\u202A-\u202E\u2066-\u2069]""")
        private val MULTI_SPACE_REGEX = Regex("""\s+""")
        private val NUMERIC_OTP_LIKE_REGEX = Regex("""^\d{4,8}$""")

        private fun sanitizeLabel(raw: CharSequence?, maxLen: Int = MAX_LABEL_CHARS): String {
            if (raw == null) return ""
            val cleaned = raw.toString()
                .replace(CONTROL_AND_BIDI_REGEX, " ")
                .replace(MULTI_SPACE_REGEX, " ")
                .trim()
            return if (cleaned.length <= maxLen) cleaned else cleaned.take(maxLen - 1).trimEnd() + "…"
        }

        private fun viewIdTail(node: AccessibilityNodeInfo): String {
            val id = node.viewIdResourceName ?: return ""
            val tail = id.substringAfterLast('/')
            if (tail.isBlank()) return ""
            return sanitizeLabel(tail.replace('_', ' ').replace('-', ' '), 48)
        }

        private fun isPasswordInputType(inputType: Int): Boolean {
            if (inputType == 0) return false
            val cls = inputType and InputType.TYPE_MASK_CLASS
            val variation = inputType and InputType.TYPE_MASK_VARIATION
            return when (cls) {
                InputType.TYPE_CLASS_TEXT ->
                    variation == InputType.TYPE_TEXT_VARIATION_PASSWORD ||
                        variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
                        variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD
                InputType.TYPE_CLASS_NUMBER ->
                    variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD
                else -> false
            }
        }

        private fun isEditableNode(node: AccessibilityNodeInfo): Boolean {
            if (node.isEditable) return true
            val cls = node.className?.toString().orEmpty()
            return cls.contains("EditText", ignoreCase = true)
        }

        private fun isSensitiveInputNode(node: AccessibilityNodeInfo): Boolean {
            if (node.isPassword || isPasswordInputType(node.inputType)) return true
            if (!isEditableNode(node)) return false
            val meta = buildString {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    node.hintText?.let { append(it).append(' ') }
                }
                node.contentDescription?.let { append(it).append(' ') }
                append(viewIdTail(node))
            }
            if (SENSITIVE_INPUT_HINT_REGEX.containsMatchIn(meta)) return true
            val text = node.text?.toString()?.trim().orEmpty()
            if (CARD_NUMBER_VALUE_REGEX.matches(text)) return true
            return false
        }

        private fun isSensitiveTextValue(text: String): Boolean {
            if (text.isBlank()) return false
            if (CARD_NUMBER_VALUE_REGEX.containsMatchIn(text)) return true
            return false
        }
    }

    private val snapshotLock = Any()
    private var snapshotGeneration: Long = 0L
    private var snapshotCreatedAtMs: Long = 0L
    private var snapshotPackage: String = ""
    private var snapshotWindowId: Int = -1
    private val snapshotNodes = LinkedHashMap<Int, SnapshotNode>()

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onDestroy() {
        clearSnapshot()
        if (instance === this) instance = null
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // No screen contents are written to the runtime journal or uploaded.
        // Invalidate any cached interactive snapshot whenever the active window changes.
        if (event == null) return
        when (event.eventType) {
            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED -> clearSnapshot()
            AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED -> {
                synchronized(snapshotLock) {
                    if (snapshotNodes.isEmpty()) return
                    val eventPkg = event.packageName?.toString().orEmpty()
                    val expired = (SystemClock.elapsedRealtime() - snapshotCreatedAtMs) > SNAPSHOT_TTL_MS
                    val differentWindow = event.windowId != -1 && snapshotWindowId != -1 && event.windowId != snapshotWindowId
                    val differentPackage = eventPkg.isNotEmpty() && snapshotPackage.isNotEmpty() && eventPkg != snapshotPackage
                    if (expired || differentWindow || differentPackage) {
                        clearSnapshotLocked()
                    }
                }
            }
        }
    }

    override fun onInterrupt() {
        clearSnapshot()
    }

    private fun clearSnapshot() {
        synchronized(snapshotLock) {
            clearSnapshotLocked()
        }
    }

    private fun clearSnapshotLocked() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            for (entry in snapshotNodes.values) {
                runCatching { entry.node.recycle() }
            }
        }
        snapshotNodes.clear()
        snapshotPackage = ""
        snapshotWindowId = -1
        snapshotCreatedAtMs = 0L
    }

    fun readVisibleText(): String {
        val root = rootInActiveWindow ?: return ""
        val output = StringBuilder()
        collectText(root, output, 0)
        return output.toString().take(10000)
    }

    private fun collectText(node: AccessibilityNodeInfo?, output: StringBuilder, depth: Int) {
        if (node == null || depth > 40 || output.length >= 10000) return
        if (!node.isPassword && !isSensitiveInputNode(node)) {
            val text = node.text?.toString()?.trim().orEmpty()
            val description = node.contentDescription?.toString()?.trim().orEmpty()
            if (text.isNotEmpty() && !isSensitiveTextValue(text)) output.append(text).append('\n')
            if (description.isNotEmpty() && description != text && !isSensitiveTextValue(description)) {
                output.append(description).append('\n')
            }
        }
        for (index in 0 until node.childCount) collectText(node.getChild(index), output, depth + 1)
    }

    /**
     * Builds a compact Skydive-style numbered accessibility tree on explicit user invocation:
     * `APP: <labelOrPkg>\n[1] role:label\n...`
     * Caps output at 45 nodes and 2500 characters. Skips password fields completely and masks
     * OTP/card-like editable inputs. Never logs or uploads screen contents.
     */
    fun getScreenTree(): String {
        val root = rootInActiveWindow ?: run {
            clearSnapshot()
            return "APP: Unknown"
        }
        val pkg = root.packageName?.toString().orEmpty()
        val appLabel = resolveAppLabel(pkg)
        val header = "APP: ${sanitizeLabel(appLabel.ifBlank { pkg.ifBlank { "Unknown" } }, 48)}"
        val sb = StringBuilder(header)
        val newSnapshot = LinkedHashMap<Int, SnapshotNode>()
        var nextId = 1
        var visited = 0

        fun recycleIfUnowned(node: AccessibilityNodeInfo, owned: Boolean) {
            if (!owned && node !== root && Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                runCatching { node.recycle() }
            }
        }

        fun visit(node: AccessibilityNodeInfo, depth: Int, ownedByParent: Boolean): Boolean {
            if (depth > MAX_DEPTH || visited >= MAX_VISIT_NODES || nextId > MAX_TREE_NODES) {
                recycleIfUnowned(node, ownedByParent)
                return false
            }
            visited++

            // Hard security: NEVER inspect, emit, or cache password nodes.
            if (node.isPassword || isPasswordInputType(node.inputType)) {
                recycleIfUnowned(node, ownedByParent)
                return false
            }

            if (!node.isVisibleToUser && depth > 0) {
                recycleIfUnowned(node, ownedByParent)
                return false
            }

            val editable = isEditableNode(node)
            val sensitiveInput = editable && isSensitiveInputNode(node)
            val clickable = node.isClickable || node.isLongClickable || node.isCheckable
            val role = classifyRole(node, editable)

            var label = when {
                sensitiveInput -> "[REDACTED]"
                editable -> {
                    val rawText = node.text?.toString().orEmpty()
                    val hint = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        node.hintText?.toString().orEmpty()
                    } else {
                        ""
                    }
                    when {
                        rawText.isNotBlank() && !isSensitiveTextValue(rawText) && !NUMERIC_OTP_LIKE_REGEX.matches(rawText.trim()) ->
                            sanitizeLabel(rawText)
                        hint.isNotBlank() -> sanitizeLabel(hint)
                        !node.contentDescription.isNullOrBlank() -> sanitizeLabel(node.contentDescription)
                        else -> viewIdTail(node)
                    }
                }
                else -> {
                    val rawText = node.text?.toString().orEmpty()
                    val desc = node.contentDescription?.toString().orEmpty()
                    val candidate = when {
                        rawText.isNotBlank() && !isSensitiveTextValue(rawText) -> rawText
                        desc.isNotBlank() && !isSensitiveTextValue(desc) -> desc
                        else -> ""
                    }
                    sanitizeLabel(candidate)
                }
            }

            var storedNode = false
            var skipChildren = false

            if (clickable && label.isBlank() && !editable) {
                val aggregated = collectChildSummary(node, maxDepth = 2)
                if (aggregated.isNotBlank()) {
                    label = aggregated
                    skipChildren = true
                }
            }

            val keep = label.isNotBlank() && (editable || clickable || role == "toggle" || role == "button" || role == "text")
            if (keep) {
                val line = "\n[$nextId] $role:$label"
                if (sb.length + line.length <= MAX_TREE_CHARS) {
                    sb.append(line)
                    newSnapshot[nextId] = SnapshotNode(
                        node = node,
                        role = role,
                        label = label,
                        isPassword = false,
                        isSensitiveInput = sensitiveInput,
                    )
                    nextId++
                    storedNode = true
                } else {
                    recycleIfUnowned(node, ownedByParent || storedNode)
                    return true
                }
            }

            var limitReached = nextId > MAX_TREE_NODES
            if (!skipChildren && !limitReached) {
                val count = node.childCount
                for (i in 0 until count) {
                    val child = node.getChild(i) ?: continue
                    if (visit(child, depth + 1, ownedByParent = false)) {
                        limitReached = true
                        break
                    }
                    if (nextId > MAX_TREE_NODES || visited >= MAX_VISIT_NODES) {
                        limitReached = true
                        break
                    }
                }
            }

            if (!storedNode) {
                recycleIfUnowned(node, ownedByParent)
            }
            return limitReached
        }

        visit(root, 0, ownedByParent = true)

        synchronized(snapshotLock) {
            clearSnapshotLocked()
            snapshotGeneration++
            snapshotCreatedAtMs = SystemClock.elapsedRealtime()
            snapshotPackage = pkg
            snapshotWindowId = root.windowId
            snapshotNodes.putAll(newSnapshot)
        }

        return sb.toString().take(MAX_TREE_CHARS)
    }

    private fun resolveAppLabel(pkg: String): String {
        if (pkg.isBlank()) return "Unknown"
        return runCatching {
            val info = packageManager.getApplicationInfo(pkg, 0)
            packageManager.getApplicationLabel(info).toString()
        }.getOrDefault(pkg)
    }

    private fun classifyRole(node: AccessibilityNodeInfo, editable: Boolean): String {
        if (editable) return "input"
        val cls = node.className?.toString().orEmpty()
        return when {
            node.isCheckable ||
                cls.contains("Switch", ignoreCase = true) ||
                cls.contains("CheckBox", ignoreCase = true) ||
                cls.contains("ToggleButton", ignoreCase = true) ||
                cls.contains("RadioButton", ignoreCase = true) -> "toggle"
            cls.contains("ImageButton", ignoreCase = true) ||
                (node.isClickable && cls.contains("ImageView", ignoreCase = true)) -> "icon"
            cls.contains("Button", ignoreCase = true) -> "button"
            node.isClickable -> "item"
            else -> "text"
        }
    }

    private fun collectChildSummary(parent: AccessibilityNodeInfo, maxDepth: Int): String {
        val parts = mutableListOf<String>()
        fun walk(n: AccessibilityNodeInfo, depth: Int) {
            if (depth > maxDepth || parts.size >= 3) return
            val count = n.childCount
            for (i in 0 until count) {
                val child = n.getChild(i) ?: continue
                try {
                    if (child.isPassword || isPasswordInputType(child.inputType) || isSensitiveInputNode(child)) {
                        continue
                    }
                    val t = child.text?.toString().orEmpty()
                    val d = child.contentDescription?.toString().orEmpty()
                    val picked = when {
                        t.isNotBlank() && !isSensitiveTextValue(t) -> sanitizeLabel(t, 40)
                        d.isNotBlank() && !isSensitiveTextValue(d) -> sanitizeLabel(d, 40)
                        else -> ""
                    }
                    if (picked.isNotBlank() && parts.none { it.equals(picked, ignoreCase = true) }) {
                        parts.add(picked)
                    } else if (parts.size < 3) {
                        walk(child, depth + 1)
                    }
                } finally {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                        runCatching { child.recycle() }
                    }
                }
            }
        }
        walk(parent, 1)
        return sanitizeLabel(parts.joinToString(" "), MAX_LABEL_CHARS)
    }

    /**
     * Safe UI-action executor backing the Skydive-style agent loop.
     * Fails closed with CONFIRMATION_REQUIRED for sensitive tap labels and
     * SENSITIVE_INPUT_BLOCKED for password/OTP/card inputs.
     */
    fun performUiAction(
        action: String,
        nodeId: Int?,
        text: String?,
        direction: String?,
    ): UiActionOutcome {
        return when (action.trim().lowercase(Locale.ROOT)) {
            "back" -> {
                clearSnapshot()
                if (performGlobalAction(GLOBAL_ACTION_BACK)) {
                    UiActionOutcome.Ok("ok")
                } else {
                    UiActionOutcome.Ok("error: back action failed")
                }
            }

            "scroll" -> {
                val dir = direction?.trim()?.lowercase(Locale.ROOT).orEmpty().ifEmpty { "down" }
                if (dir != "down" && dir != "up") {
                    return UiActionOutcome.Ok("error: unsupported scroll direction '$dir'")
                }
                val scrollAction = if (dir == "down") {
                    AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
                } else {
                    AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
                }
                val target = if (nodeId != null) {
                    val entry = resolveSnapshotNode(nodeId)
                    findScrollableAncestor(entry?.node) ?: findFirstScrollable(rootInActiveWindow, scrollAction, 0)
                } else {
                    findFirstScrollable(rootInActiveWindow, scrollAction, 0)
                }
                if (target == null) {
                    return UiActionOutcome.Ok("error: no scrollable container found")
                }
                val ok = runCatching { target.performAction(scrollAction) }.getOrDefault(false)
                if (ok) clearSnapshot()
                UiActionOutcome.Ok(if (ok) "ok" else "error: scroll failed")
            }

            "tap" -> {
                if (nodeId == null) {
                    return UiActionOutcome.Ok("error: nodeId is required for tap")
                }
                val entry = resolveSnapshotNode(nodeId)
                    ?: return UiActionOutcome.Ok("error: stale or unknown nodeId; refresh screen tree")
                val node = entry.node
                if (!node.refresh()) {
                    clearSnapshot()
                    return UiActionOutcome.Ok("error: target node is no longer on screen")
                }
                if (entry.isPassword || node.isPassword || isPasswordInputType(node.inputType) || entry.isSensitiveInput) {
                    return UiActionOutcome.Error(
                        "SENSITIVE_INPUT_BLOCKED",
                        "Refused to interact directly with a password or sensitive input field.",
                    )
                }

                // Hard fail-closed confirmation gate on target node & its own children.
                val sensitiveLabel = findSensitiveTapLabel(node, entry.label)
                if (sensitiveLabel != null) {
                    return UiActionOutcome.Error(
                        "CONFIRMATION_REQUIRED",
                        "Confirmation required before tapping \"$sensitiveLabel\".",
                    )
                }

                val clickTarget = findClickableTarget(node)
                    ?: return UiActionOutcome.Ok("error: target element is not clickable")
                if (clickTarget !== node) {
                    val parentSensitive = findSensitiveTapLabel(clickTarget, clickTarget.contentDescription?.toString().orEmpty(), inspectChildren = false)
                    if (parentSensitive != null) {
                        return UiActionOutcome.Error(
                            "CONFIRMATION_REQUIRED",
                            "Confirmation required before tapping \"$parentSensitive\".",
                        )
                    }
                }
                val ok = runCatching { clickTarget.performAction(AccessibilityNodeInfo.ACTION_CLICK) }.getOrDefault(false)
                if (ok) clearSnapshot()
                UiActionOutcome.Ok(if (ok) "ok" else "error: tap failed")
            }

            "type" -> {
                if (nodeId == null) {
                    return UiActionOutcome.Ok("error: nodeId is required for type")
                }
                if (text == null) {
                    return UiActionOutcome.Ok("error: text is required for type")
                }
                if (text.length > MAX_TYPE_CHARS) {
                    return UiActionOutcome.Ok("error: text exceeds maximum length of $MAX_TYPE_CHARS characters")
                }
                val entry = resolveSnapshotNode(nodeId)
                    ?: return UiActionOutcome.Ok("error: stale or unknown nodeId; refresh screen tree")
                val node = entry.node
                if (!node.refresh()) {
                    clearSnapshot()
                    return UiActionOutcome.Ok("error: target node is no longer on screen")
                }
                if (entry.isPassword || entry.isSensitiveInput || isSensitiveInputNode(node)) {
                    return UiActionOutcome.Error(
                        "SENSITIVE_INPUT_BLOCKED",
                        "Refused to type into a password or sensitive input field.",
                    )
                }
                if (!isEditableNode(node)) {
                    return UiActionOutcome.Ok("error: target element is not editable")
                }
                runCatching { node.performAction(AccessibilityNodeInfo.ACTION_FOCUS) }
                val args = Bundle().apply {
                    putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
                }
                val ok = runCatching {
                    node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
                }.getOrDefault(false)
                if (ok) clearSnapshot()
                UiActionOutcome.Ok(if (ok) "ok" else "error: unable to set text")
            }

            else -> UiActionOutcome.Ok("error: unsupported action '$action'")
        }
    }

    private fun resolveSnapshotNode(nodeId: Int): SnapshotNode? {
        val root = rootInActiveWindow
        val livePkg = root?.packageName?.toString().orEmpty()
        val liveWindow = root?.windowId ?: -1
        synchronized(snapshotLock) {
            if (snapshotNodes.isEmpty()) return null
            val expired = (SystemClock.elapsedRealtime() - snapshotCreatedAtMs) > SNAPSHOT_TTL_MS
            val windowChanged = snapshotWindowId != -1 && liveWindow != -1 && liveWindow != snapshotWindowId
            val pkgChanged = snapshotPackage.isNotEmpty() && livePkg.isNotEmpty() && livePkg != snapshotPackage
            if (expired || windowChanged || pkgChanged) {
                clearSnapshotLocked()
                return null
            }
            return snapshotNodes[nodeId]
        }
    }

    private fun findSensitiveTapLabel(
        node: AccessibilityNodeInfo,
        cachedLabel: String,
        inspectChildren: Boolean = true,
    ): String? {
        val candidates = mutableListOf<String>()
        if (cachedLabel.isNotBlank()) candidates.add(sanitizeLabel(cachedLabel, 80))
        node.text?.let { candidates.add(sanitizeLabel(it, 80)) }
        node.contentDescription?.let { candidates.add(sanitizeLabel(it, 80)) }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            node.hintText?.let { candidates.add(sanitizeLabel(it, 80)) }
        }
        val tail = viewIdTail(node)
        if (tail.isNotBlank()) candidates.add(tail)

        if (inspectChildren) {
            val count = minOf(node.childCount, 10)
            for (i in 0 until count) {
                val child = node.getChild(i) ?: continue
                try {
                    if (!child.isPassword && !isPasswordInputType(child.inputType)) {
                        child.text?.let { candidates.add(sanitizeLabel(it, 80)) }
                        child.contentDescription?.let { candidates.add(sanitizeLabel(it, 80)) }
                    }
                } finally {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                        runCatching { child.recycle() }
                    }
                }
            }
        }

        for (raw in candidates) {
            val norm = raw.trim().lowercase(Locale.ROOT)
            if (norm.isEmpty()) continue
            if (norm in SAFE_DISMISS_EXACT) continue
            if (SENSITIVE_TAP_REGEX.containsMatchIn(norm)) {
                return sanitizeLabel(raw, 48)
            }
        }
        return null
    }

    private fun findClickableTarget(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        var current: AccessibilityNodeInfo? = node
        var hops = 0
        while (current != null && hops <= 3) {
            if (current.isClickable) return current
            current = current.parent
            hops++
        }
        return null
    }

    private fun findScrollableAncestor(node: AccessibilityNodeInfo?): AccessibilityNodeInfo? {
        var current = node
        var hops = 0
        while (current != null && hops <= 6) {
            if (current.isScrollable) return current
            current = current.parent
            hops++
        }
        return null
    }

    private fun findFirstScrollable(
        node: AccessibilityNodeInfo?,
        scrollAction: Int,
        depth: Int,
    ): AccessibilityNodeInfo? {
        if (node == null || depth > 20) return null
        if (node.isVisibleToUser && node.isScrollable) {
            val supports = node.actionList.any { it.id == scrollAction }
            if (supports || node.actionList.isEmpty()) return node
        }
        for (i in 0 until node.childCount) {
            val found = findFirstScrollable(node.getChild(i), scrollAction, depth + 1)
            if (found != null) return found
        }
        return null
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
