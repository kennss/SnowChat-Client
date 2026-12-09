/**
 * @file        SecureClipboard.kt
 * @description Android side of snowchat/secure_clipboard (W-18, 2026-12-08). Copies text the user
 *              chose to copy with two optional marks:
 *                - sensitive: ClipDescription.EXTRA_IS_SENSITIVE in the description extras, so the
 *                  Android 13+ clipboard preview hides it (a rendering hint, not protection — the
 *                  string key is used below API 33, as the platform guide says).
 *                - lifetimeMs: Android has no expiry for a clip, so this clears it once the time is
 *                  up — only while it is still the clip made here (recognised by a random label),
 *                  and only when the app has window focus: Android 10+ lets only the focused app
 *                  (or the keyboard) read the clipboard, so an expiry reached in the background is
 *                  kept and checked again on the next focus. A process that dies first clears
 *                  nothing; nor can this reach a keyboard's own clipboard history.
 * @author      Kennt Kim
 * @company     Calida Lab
 * @created     2026-12-08
 * @lastUpdated 2026-12-08
 *
 * @functions
 *  - SecureClipboard.handle(call, result): the channel's "copy" method
 *  - SecureClipboard.onFocus(): an expiry due while the app had no focus is checked now
 *
 * Notes:
 *  - pendingLabel / pendingDeadline: the clip to clear and when (SystemClock.elapsedRealtime, ms).
 *  - The copied text is never logged and not kept here — only the random label is.
 */

package com.snowchat.snowchat

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.os.SystemClock
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

class SecureClipboard(
    private val context: Context,
    private val hasFocus: () -> Boolean,
) {
    private val handler = Handler(Looper.getMainLooper())
    private var pendingLabel: String? = null
    private var pendingDeadline = 0L
    private val expiry = Runnable { expireIfDue() }

    private val clipboard: ClipboardManager?
        get() = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "copy") {
            result.notImplemented()
            return
        }
        val text = call.argument<String>("text")
        val manager = clipboard
        if (text == null || manager == null) {
            result.success(false)
            return
        }
        val sensitive = call.argument<Boolean>("sensitive") == true
        val lifetimeMs = call.argument<Number>("lifetimeMs")?.toLong()

        val label = "snowchat-" + UUID.randomUUID().toString()
        val clip = ClipData.newPlainText(label, text)
        if (sensitive) {
            val extras = PersistableBundle()
            val key = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                ClipDescription.EXTRA_IS_SENSITIVE
            } else {
                "android.content.extra.IS_SENSITIVE"
            }
            extras.putBoolean(key, true)
            clip.description.extras = extras
        }
        try {
            manager.setPrimaryClip(clip)
        } catch (e: RuntimeException) {
            result.success(false)
            return
        }

        handler.removeCallbacks(expiry)
        if (lifetimeMs != null && lifetimeMs > 0) {
            pendingLabel = label
            pendingDeadline = SystemClock.elapsedRealtime() + lifetimeMs
            handler.postDelayed(expiry, lifetimeMs)
        } else {
            // A newer copy replaces the clip an older expiry was waiting for.
            pendingLabel = null
        }
        result.success(true)
    }

    /** The app has window focus again: an expiry reached meanwhile is checked now. */
    fun onFocus() {
        expireIfDue()
    }

    private fun expireIfDue() {
        val label = pendingLabel ?: return
        if (SystemClock.elapsedRealtime() < pendingDeadline) return
        // Without focus Android 10+ answers no description; keep it for the next focus.
        if (!hasFocus()) return
        val manager = clipboard ?: return
        val current = try {
            manager.primaryClipDescription?.label?.toString()
        } catch (e: RuntimeException) {
            null
        }
        pendingLabel = null
        if (current != label) return // the user copied something else since
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                manager.clearPrimaryClip()
            } else {
                manager.setPrimaryClip(ClipData.newPlainText("", ""))
            }
        } catch (e: RuntimeException) {
            // Nothing else to do: the clip stays until something else is copied.
        }
    }
}
