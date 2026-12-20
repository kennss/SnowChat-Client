/**
 * @file        MainActivity.kt
 * @description Android main Activity. Hosts the only FlutterEngine for the
 *              entire app — chat and call screens all render in this Activity.
 *              It is the host Activity of flutter_native_callkit
 *              (NativeCallKit.registerHost, design 2026-12-18-native-callkit-design
 *              §7.4): the plugin's notification Decline / Hang up go to its call
 *              service while this Activity is alive, and to its DeclineActivity
 *              (which opens this one) otherwise.
 *              SC-37 (D7 / D15): it is shown over the keyguard only for a
 *              call, decided here rather than by the manifest. Two values:
 *              "a call may show over the keyguard" — the plugin's AcceptGrant
 *              (acceptPending from the Answer tap until the call is under way,
 *              callUnderWay while an answered or outgoing call lives, none when
 *              it ends; design §7.3) — sets setShowWhenLocked; with
 *              KeyguardManager.isKeyguardLocked it gives keyguardOverlay (both
 *              true), sent to Dart on every change — Dart's app lock locks on
 *              its rising edge.
 *
 *              Option 2 (dedicated CallActivity hosting a cached engine)
 *              was attempted on 2026-05-06 and reverted: FlutterFragment
 *              exclusively locks an attached engine, so a second Activity
 *              cannot attach to the same engine. WebRTC peer connection
 *              state lives in the Dart isolate, which would have to be
 *              re-hosted in a native foreground service to support a
 *              separate CallActivity — out of scope for now.
 *
 *              When /call ends with the keyguard still locked, app.dart's
 *              idle listener calls SystemNavigator.pop() to finish this
 *              Activity, returning the user to the lock screen. A call declined
 *              while the app was closed and the device unlocked brings this
 *              Activity up only to tell the caller; Dart then sends it to the
 *              back (snowchat/keyguard moveTaskToBack, design §7.4).
 *
 *              SignalBridge / SignalStore were retired during the Pure
 *              Dart migration (Phase 6.x); the Kotlin file + Gradle
 *              libsignal dependency were removed 2026-04-21.
 * @author      Kennt Kim
 * @company     Calida Lab
 * @created     2026-03-29
 * @lastUpdated 2026-12-19 (flutter_native_callkit replaces the flutter_callkit_incoming fork, design
 *              Documentation/TO-DO/2026-12-18-native-callkit-design.md §8 / §8.1: registerHost; the
 *              keyguard grant is the plugin's AcceptGrant — no intent extra, no setCallOverKeyguard;
 *              the snowchat/call_service channel and OngoingCallService are gone (the plugin's call
 *              service holds the phoneCall + microphone foreground service and retries the microphone
 *              type when this Activity resumes); the snowchat/voip_decline_recovery channel is gone
 *              (a cold decline is the plugin's declinedByUser tombstone); snowchat/keyguard gains
 *              moveTaskToBack; onCreate removes what the fork left on the device — its PhoneAccount,
 *              its preferences files and the old call notification channels).
 *              Earlier 2026-12-17 (snowchat/call_service start / stop — OngoingCallService, the call's
 *              foreground service of types phoneCall + microphone: without it audioserver silenced
 *              the call's microphone about 5 s after the user left the app; onResume lets it start
 *              or take the microphone type when the app was not visible at the request. Design
 *              Documentation/TO-DO/2026-12-17-android-call-mic-background-design.md). Earlier 2026-12-17 (snowchat/call_cue playReconnectCue — a double beep (ToneGenerator
 *              TONE_PROP_BEEP2 on STREAM_VOICE_CALL) while a call reconnects; no audio focus, mode
 *              or speakerphone change, so the call's audio stays as it is. Design
 *              Documentation/TO-DO/2026-12-17-call-reconnect-design.md §6.5). Earlier 2026-12-15 (in-app AI removed — the LiteRT-LM bridge and the snowchat/device_capability channel are gone). Earlier 2026-12-14 (onCreate removes this app's tasks that hold no activity — a Recents card
 *              whose activity was gone restored its task with a second MainActivity, a second engine:
 *              two sockets under one device id replaced each other and calls failed both ways; the
 *              manifest's autoRemoveFromRecents keeps new ones from staying). Earlier 2026-12-09 (a re-created Activity — savedInstanceState present — drops the link of its
 *              intent before the engine attaches: onNewIntent keeps the last link intent with setIntent,
 *              and app_links reads getIntent() on every attach, so a re-creation opened that link again;
 *              call-accept extras stay). Earlier 2026-12-08 (snowchat/secure_clipboard — SecureClipboard copies with the sensitive mark and
 *              clears a clip with a lifetime; onWindowFocusChanged gives it the focus it needs to check
 *              the clip, W-18). Earlier 2026-12-06 (the keyguard is watched with USER_PRESENT / SCREEN_OFF / SCREEN_ON broadcasts on every API
 *              level: KeyguardManager.addKeyguardLockedStateListener needs SUBSCRIBE_TO_KEYGUARD_LOCKED_STATE, which no store
 *              app can hold — 1010 threw a SecurityException in onCreate and did not start on Android 13+).
 *              Earlier 2026-12-01 (SC-08: the snowchat/diag_log channel is gone (it wrote Dart lines —
 *              call lifecycle, nonces — to logcat in release builds); the decline recovery
 *              channel logs no nonce). Earlier 2026-12-01 (SC-37: no showWhenLocked in the manifest — setShowWhenLocked follows
 *              KeyguardCallGrant (a recorded user accept, consumed once, or Dart's
 *              setCallOverKeyguard); keyguardOverlay is sent to Dart after onNewIntent (before
 *              resume), on every onStart and on every keyguard change (USER_PRESENT / SCREEN_OFF /
 *              SCREEN_ON); Dart asks it with getKeyguardOverlay at startup;
 *              intent extras are read in try/catch).
 *              Earlier 2026-11-27 (comments: no wallet screens any more — chat and call only).
 *              Earlier 2026-11-11 (snowchat/mlkit_translation — TranslationBridge owns
 *              Android on-device translation natively; the google_mlkit_*
 *              Flutter plugins were removed so iOS no longer links ML Kit.
 *              cleanUpFlutterEngine releases the ML Kit translators).
 *              Earlier 2026-05-06 (snowchat/device_capability channel — exposes
 *              ActivityManager.MemoryInfo.totalMem to Dart for the
 *              SnowChat AI tile RAM gate. Cold-launch auto-download was
 *              removed on the Dart side; the gate decides whether the
 *              user even sees the model download flow. Earlier same-day:
 *              option 1 restored — single-host MainActivity,
 *              showWhenLocked manifest, snowchat/keyguard channel for the
 *              Dart-side post-call activity-finish)
 *
 * @functions
 *  - MainActivity.attachBaseContext(): wraps the base context with an
 *    English locale so every Resources.getConfiguration call from this
 *    Activity (and its child services that derive their context from
 *    here) resolves to English regardless of the device language setting.
 *  - MainActivity.onCreate(): registers this Activity as the call plugin's host, follows its
 *    keyguard grant, removes the fork's leftovers, watches the keyguard.
 *  - MainActivity.configureFlutterEngine(): registers the four
 *    SnowChat-owned MethodChannels — mlkit_translation (TranslationBridge),
 *    keyguard, secure_clipboard, call_cue.
 *  - MainActivity.removeFlutterCallkitIncomingLeftovers(): unregisters the fork's PhoneAccount, deletes
 *    its preferences files and the old call notification channels — idempotent, on every onCreate.
 *  - MainActivity.playReconnectCue(): the short double beep while a call
 *    reconnects — ToneGenerator on the voice call stream, nothing else touched.
 *  - MainActivity.removeEmptyTasks(): removes this app's Recents tasks that hold no activity.
 *  - MainActivity.onWindowFocusChanged(hasFocus): a clipboard expiry reached without focus is
 *    checked when focus comes back (SecureClipboard).
 *  - MainActivity.cleanUpFlutterEngine(): detaches TranslationBridge and
 *    closes its ML Kit translators when the engine goes away.
 *  - MainActivity.applyShowWhenLocked() / sendKeyguardOverlay(): the window flag, and the value
 *    Dart gets
 *
 * Notes:
 *  - keyguardOverlay = AcceptGrant.showWhenLocked && isKeyguardLocked. An
 *    intent proves nothing (this Activity is exported); only the plugin's
 *    grant, entered synchronously inside its non-exported Answer Activities, does.
 *  - The fork's identifiers in the companion object (PhoneAccount component and id, preferences
 *    files, notification channels) are those of flutter_callkit_incoming at ref 738b160 and of the
 *    removed OngoingCallService; they name only what the cleanup deletes.
 */

package com.snowchat.snowchat

import android.app.ActivityManager
import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.Configuration
import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.telecom.PhoneAccountHandle
import android.telecom.TelecomManager
import android.util.Log
import android.view.WindowManager
import androidx.core.content.ContextCompat
import com.calidalab.nativecallkit.AcceptGrant
import com.calidalab.nativecallkit.NativeCallKit
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

class MainActivity : FlutterFragmentActivity() {

    private var translationBridge: TranslationBridge? = null

    // SC-37: the snowchat/keyguard channel, kept to send keyguardOverlay.
    private var keyguardChannel: MethodChannel? = null

    // W-18: snowchat/secure_clipboard (sensitive mark, lifetime).
    private var secureClipboard: SecureClipboard? = null
    private var secureClipboardChannel: MethodChannel? = null

    /**
     * The plugin's keyguard grant changed (an Answer tap, the call under way, the call ended —
     * design §7.3). Called on the main thread, synchronously inside the transition, so the window
     * flag and keyguardOverlay are set before the host is brought to the front.
     */
    private val grantListener = AcceptGrant.Listener {
        applyShowWhenLocked()
        sendKeyguardOverlay()
    }

    /**
     * The keyguard may have changed: the device was unlocked (USER_PRESENT), the screen went off or
     * on. On every API level — KeyguardManager.addKeyguardLockedStateListener (API 33+) needs
     * SUBSCRIBE_TO_KEYGUARD_LOCKED_STATE, a permission no store app can hold, and threw a
     * SecurityException in onCreate (1010 did not start on Android 13+). SCREEN_ON covers a
     * keyguard that locks a while after the screen went off: nothing shows over it before the
     * screen is on again, and isKeyguardLocked is read then.
     */
    private val keyguardReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            sendKeyguardOverlay()
        }
    }
    private var keyguardReceiverRegistered = false

    override fun onCreate(savedInstanceState: Bundle?) {
        // A re-created Activity (the system destroyed it and restores it) still
        // holds the last intent it was given — onNewIntent keeps link intents
        // with setIntent — and app_links reads getIntent() when the new engine
        // attaches in super.onCreate. That link was handled already: drop its
        // data so it is not opened again. Extras stay (they grant nothing).
        if (savedInstanceState != null && intent?.data != null) {
            setIntent(Intent(intent).setData(null))
        }
        super.onCreate(savedInstanceState)
        removeEmptyTasks()
        removeFlutterCallkitIncomingLeftovers()
        // The call plugin's host (design §7.4): registered before the first onResume — the plugin
        // counts only registered Activities, and retries a call's microphone foreground type when
        // its host resumes.
        NativeCallKit.registerHost(this)
        // Before the window is shown (onResume): a cold start through Answer is shown over the
        // keyguard only while the plugin's grant — entered in its own Answer Activity — says so.
        NativeCallKit.acceptGrant(this).addListener(grantListener)
        applyShowWhenLocked()
        watchKeyguard()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        // Warm: onNewIntent comes before onResume. The intent itself grants
        // nothing; the grant listener already ran at the Answer tap — this only
        // re-reads the grant and the keyguard so Dart has keyguardOverlay before
        // the first frame after the resume.
        applyShowWhenLocked()
        sendKeyguardOverlay()
    }

    override fun onStart() {
        super.onStart()
        sendKeyguardOverlay()
    }

    override fun onDestroy() {
        // The grant holds its listeners strongly: without this the Activity leaks.
        NativeCallKit.acceptGrant(this).removeListener(grantListener)
        unwatchKeyguard()
        super.onDestroy()
    }

    /**
     * Removes this app's tasks that hold no activity — Recents cards whose activity is gone. With
     * taskAffinity="" a launch skips such a task and starts MainActivity in a new one, while the
     * old card stays; opening it later restores that task with a second MainActivity — a second
     * FlutterEngine in this process: two sockets under one device id replaced each other every few
     * seconds and calls failed both ways (2026-12-14). autoRemoveFromRecents (manifest) keeps new
     * ones from staying after a finish, a force stop or an app update; this clears those left by
     * builds without it. A task with an activity — this one, an incoming-call screen — is kept.
     */
    private fun removeEmptyTasks() {
        val am = getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager ?: return
        try {
            for (task in am.appTasks) {
                if (task.taskInfo.numActivities == 0) task.finishAndRemoveTask()
            }
        } catch (e: Exception) {
            Log.w("SnowChatDiag", "[task:native] empty tasks not removed: ${e.javaClass.simpleName}")
        }
    }

    /**
     * Removes what flutter_callkit_incoming and the app's own call service left on the device
     * (design §8 / §8.1, §9). Idempotent and cheap — run on every onCreate rather than once behind
     * a marker, which would itself be state to keep: unregistering an account that is not there,
     * deleting a missing file or channel does nothing.
     *  - The fork's self-managed PhoneAccount. core-telecom registers its own handle and
     *    unregisters only that one, so the old account stays unless removed; its
     *    ConnectionService class is gone, so the handle is built from the fork's strings.
     *  - Its preferences files: flutter_callkit_incoming (ACTIVE_CALLS — call ids and extras) and
     *    snowchat_voip_decline (the old cold-decline record).
     *  - The old call notification channels (incoming / ongoing / missed of the fork, the ongoing
     *    one of OngoingCallService): they would stay in the app's notification settings, and the
     *    missed-call notifications still in them go with them.
     * Each step is on its own: one failing does not stop the others. Logs only the exception class.
     */
    private fun removeFlutterCallkitIncomingLeftovers() {
        try {
            val telecom = getSystemService(TelecomManager::class.java)
            telecom?.unregisterPhoneAccount(
                PhoneAccountHandle(
                    ComponentName(packageName, FORK_CONNECTION_SERVICE),
                    FORK_PHONE_ACCOUNT_ID,
                ),
            )
        } catch (e: RuntimeException) {
            Log.w("SnowChatDiag", "[callkit:native] old phone account not removed: ${e.javaClass.simpleName}")
        }
        for (name in OLD_PREFERENCES_FILES) {
            try {
                deleteSharedPreferences(name)
            } catch (e: RuntimeException) {
                Log.w("SnowChatDiag", "[callkit:native] old preferences not removed: ${e.javaClass.simpleName}")
            }
        }
        val notifications = getSystemService(NotificationManager::class.java) ?: return
        for (channel in OLD_NOTIFICATION_CHANNELS) {
            try {
                notifications.deleteNotificationChannel(channel)
            } catch (e: RuntimeException) {
                Log.w("SnowChatDiag", "[callkit:native] old notification channel not removed: ${e.javaClass.simpleName}")
            }
        }
    }

    /** The window shows over the keyguard only while a call may. */
    private fun applyShowWhenLocked() {
        val allowed = NativeCallKit.acceptGrant(this).showWhenLocked
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(allowed)
        } else {
            @Suppress("DEPRECATION")
            if (allowed) {
                window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED)
            } else {
                window.clearFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED)
            }
        }
    }

    private fun keyguardLocked(): Boolean {
        val km = applicationContext.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        return km?.isKeyguardLocked == true
    }

    /** keyguardOverlay: a call may show over the keyguard AND it is locked. */
    private fun keyguardOverlay(): Boolean =
        NativeCallKit.acceptGrant(this).showWhenLocked && keyguardLocked()

    private fun sendKeyguardOverlay() {
        keyguardChannel?.invokeMethod("keyguardOverlay", keyguardOverlay())
    }

    private fun watchKeyguard() {
        if (keyguardReceiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_USER_PRESENT)
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
        }
        ContextCompat.registerReceiver(
            this,
            keyguardReceiver,
            filter,
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        keyguardReceiverRegistered = true
    }

    private fun unwatchKeyguard() {
        if (!keyguardReceiverRegistered) return
        unregisterReceiver(keyguardReceiver)
        keyguardReceiverRegistered = false
    }

    // 2026-05-08 i18n locale lock (Phase 0) — match iOS
    // CFBundleLocalizations=['en']. Wraps the Activity's base context
    // with an English locale so Resources lookups inside our process
    // return English strings even when the device is set to Korean.
    // Companion build-time guard sits in app/build.gradle.kts
    // (resourceConfigurations.add("en")). The call plugin's incoming-call
    // screen and notifications read this app's resources (res/values
    // strings.xml overrides its labels), English only as well. A
    // self-managed call has no system incoming-call UI of its own.
    override fun attachBaseContext(newBase: Context?) {
        val english = Locale("en")
        Locale.setDefault(english)
        val baseConfig = newBase?.resources?.configuration
        val config = if (baseConfig != null) Configuration(baseConfig) else Configuration()
        config.setLocale(english)
        val wrapped = newBase?.createConfigurationContext(config)
        super.attachBaseContext(wrapped ?: newBase)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // On-device translation (ML Kit) — Android side of the per-platform
        // translation channel; iOS uses Apple Translation natively.
        translationBridge?.detach()
        translationBridge = TranslationBridge(flutterEngine)

        // [SnowChat 2026-12-17] The reconnect cue (CallService, while a call
        // has lost its path). Design 2026-12-17-call-reconnect-design §6.5.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "snowchat/call_cue",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "playReconnectCue" -> {
                    playReconnectCue()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // [SnowChat 2026-05-06, SC-37 2026-12-01] Keyguard channel.
        //
        // Dart → native: `isLocked` (the plain keyguard state — app.dart's
        // idle listener finishes this Activity when a call ends over the
        // locked keyguard), `getKeyguardOverlay` (asked once at startup: a
        // value sent before the isolate ran is dropped by the engine) and
        // `moveTaskToBack` (2026-12-19, design §7.4: after a call declined
        // while the app was closed has been told to the caller with the
        // device unlocked, this Activity goes to the back — SystemNavigator.pop
        // would finish it and take the engine down). The "a call is under
        // way" value (D15) is the call plugin's grant now, not Dart's.
        // Native → Dart: `keyguardOverlay` on every change of either value.
        //
        // KeyguardManager.isKeyguardLocked is a sync call against the OS
        // state; safe on the main thread.
        val keyguard = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "snowchat/keyguard",
        )
        keyguardChannel = keyguard
        keyguard.setMethodCallHandler { call, result ->
            when (call.method) {
                "getKeyguardOverlay" -> result.success(keyguardOverlay())
                "moveTaskToBack" -> result.success(moveTaskToBack(true))
                "isLocked" -> {
                    val km = applicationContext
                        .getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
                    val locked = km?.isKeyguardLocked == true
                    val secure = km?.isKeyguardSecure == true
                    val deviceLocked = km?.isDeviceLocked == true
                    Log.d(
                        "SnowChatDiag",
                        "[keyguard:native] isLocked=$locked secure=$secure deviceLocked=$deviceLocked",
                    )
                    result.success(locked)
                }
                else -> result.notImplemented()
            }
        }

        // [SnowChat 2026-12-08, W-18] Secure clipboard — the sensitive mark and a lifetime
        // for what the user copies (recovery phrase, messages). The text is never logged.
        val clipboard = SecureClipboard(applicationContext) { hasWindowFocus() }
        secureClipboard = clipboard
        val clipboardChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "snowchat/secure_clipboard",
        )
        secureClipboardChannel = clipboardChannel
        clipboardChannel.setMethodCallHandler { call, result -> clipboard.handle(call, result) }
    }

    /**
     * The reconnect cue: a double beep on the voice call stream, at the
     * stream's own volume. ToneGenerator takes no audio focus and changes no
     * audio mode or speakerphone, so the call's audio route stays as it is.
     * Released once the tone is over.
     */
    private fun playReconnectCue() {
        try {
            val tone = ToneGenerator(AudioManager.STREAM_VOICE_CALL, 70)
            tone.startTone(ToneGenerator.TONE_PROP_BEEP2, 400)
            Handler(Looper.getMainLooper()).postDelayed({ tone.release() }, 800)
        } catch (e: RuntimeException) {
            Log.w("SnowChatCallCue", "reconnect cue failed: ${e.javaClass.simpleName}")
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) secureClipboard?.onFocus()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        keyguardChannel?.setMethodCallHandler(null)
        keyguardChannel = null
        secureClipboardChannel?.setMethodCallHandler(null)
        secureClipboardChannel = null
        translationBridge?.detach()
        translationBridge = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private companion object {
        /** The fork's ConnectionService (InAppCallManager.kt), by name: the class is gone. */
        const val FORK_CONNECTION_SERVICE = "com.hiennv.flutter_callkit_incoming.CallkitConnectionService"

        /** The fork's PhoneAccount id (InAppCallManager.ACCOUNT_ID). */
        const val FORK_PHONE_ACCOUNT_ID = "flutter_callkit_incoming_in_app_call_account"

        /** The fork's ACTIVE_CALLS store (SharedPreferencesUtils) and its cold-decline record (CallkitConnection). */
        val OLD_PREFERENCES_FILES = listOf("flutter_callkit_incoming", "snowchat_voip_decline")

        /** The fork's channels (CallkitNotificationManager) and OngoingCallService's. */
        val OLD_NOTIFICATION_CHANNELS = listOf(
            "callkit_incoming_channel_id",
            "callkit_ongoing_channel_id",
            "callkit_missed_channel_id",
            "snowchat_call_ongoing",
        )
    }
}
