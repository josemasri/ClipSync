package com.clipsync.service

import android.accessibilityservice.AccessibilityService
import android.view.accessibility.AccessibilityEvent

class ClipboardAccessibilityService : AccessibilityService() {

    override fun onServiceConnected() {
        instance = this
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // why: presence of a connected accessibility service is the only reliable way to read
        // the clipboard while in the background on Android 10+; ClipboardManager listener is
        // gated by foreground status. The foreground service polls on its own cadence.
        ClipSyncForegroundService.notifyClipboardMaybeChanged()
    }

    override fun onInterrupt() {}

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    companion object {
        @Volatile var instance: ClipboardAccessibilityService? = null
            private set

        fun isEnabled(): Boolean = instance != null
    }
}
