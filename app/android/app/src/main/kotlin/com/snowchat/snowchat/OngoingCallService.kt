/**
 * @file        OngoingCallService.kt
 * @description The foreground service of a call in progress, with the types phoneCall and
 *              microphone. Android gives a backgrounded app the microphone only through a
 *              foreground service of type microphone: without one, audioserver silenced the
 *              call's capture about 5 s after the user left the app ("App op 27 missing,
 *              silencing record", Galaxy 2026-12-17) and the peer heard nothing while the call
 *              stayed up. The plugin's calling service was of type phoneCall alone, and an
 *              outgoing call had no service at all.
 *              Design: Documentation/TO-DO/2026-12-17-android-call-mic-background-design.md.
 *
 *              Its life is the call's microphone: Dart (CallService, through the
 *              snowchat/call_service channel in MainActivity) asks for it once the call has
 *              opened the microphone and lets it go when the call is cleaned up. It holds no
 *              stream: WebRTC captures as before; this only keeps the process "foreground +
 *              microphone".
 * @author      Kennt Kim
 * @company     Calida Lab
 * @created     2026-12-17
 * @lastUpdated 2026-12-17
 *
 * @functions
 *  - OngoingCallService.request(context): the call wants the service — started now when this
 *    process is visible, else when it next is ([onAppVisible]); a running service without the
 *    microphone type gets it added
 *  - OngoingCallService.release(context): the call is over — stops the service (idempotent)
 *  - OngoingCallService.onAppVisible(context): MainActivity.onResume — does what [request]
 *    could not do while the app was not visible
 *  - OngoingCallService.onStartCommand(): goes foreground (phoneCall + microphone, or phoneCall
 *    alone when Android refuses the microphone type)
 *
 * Notes:
 *  - Android 14+ (while-in-use): a microphone-type foreground service can only be created, or
 *    given that type, while the app is visible — otherwise startForeground throws a
 *    SecurityException. So the service is started only while this process is visible
 *    (ActivityManager.getMyMemoryState: IMPORTANCE_FOREGROUND — the plugin's incoming-call
 *    activities are in this process too), and falls back to phoneCall alone (no while-in-use
 *    rule; needs MANAGE_OWN_CALLS) when the type is refused anyway; the microphone type is
 *    added when the app is visible again.
 *  - A service started with startForegroundService must call startForeground: a release that
 *    comes before onStartCommand still goes foreground once, then stops.
 *  - The notification names nobody ("SnowChat Call" / "Ongoing call"). Nothing about the call
 *    is logged.
 *  - State is per process (companion): the call lives in this process's Dart isolate.
 */

package com.snowchat.snowchat

import android.Manifest
import android.app.ActivityManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

class OngoingCallService : Service() {

    companion object {
        private const val TAG = "SnowChatCallService"
        private const val CHANNEL_ID = "snowchat_call_ongoing"
        private const val NOTIFICATION_ID = 0x5C0A11

        /** A call wants the service (request), until it is over (release). */
        @Volatile
        private var wanted = false

        /** The service has gone foreground and is not destroyed. */
        @Volatile
        private var running = false

        /** The running service holds the microphone type. */
        @Volatile
        private var hasMicrophone = false

        /**
         * The call has opened the microphone. Returns true when the service runs (or was just
         * started) — false when it waits for the app to be visible.
         */
        fun request(context: Context): Boolean {
            wanted = true
            if (running) {
                if (!hasMicrophone) addMicrophone(context)
                return true
            }
            if (!appVisible(context)) {
                Log.i(TAG, "call service waits for the app to be visible")
                return false
            }
            return try {
                ContextCompat.startForegroundService(context, Intent(context, OngoingCallService::class.java))
                true
            } catch (e: RuntimeException) {
                // ForegroundServiceStartNotAllowedException (API 31+) is an IllegalStateException.
                Log.w(TAG, "call service not started: ${e.javaClass.simpleName}")
                false
            }
        }

        /** The call is over. */
        fun release(context: Context) {
            wanted = false
            // Not running yet: onStartCommand sees [wanted] false, goes foreground once (the
            // startForegroundService contract) and stops.
            if (running) context.stopService(Intent(context, OngoingCallService::class.java))
        }

        /** MainActivity.onResume: a request made while the app was not visible. */
        fun onAppVisible(context: Context) {
            if (wanted && (!running || !hasMicrophone)) request(context)
        }

        private fun addMicrophone(context: Context) {
            if (!appVisible(context) || !microphoneGranted(context)) return
            try {
                // Delivered to the running service's onStartCommand, which calls
                // startForeground again with both types (the app is visible now).
                context.startService(Intent(context, OngoingCallService::class.java))
            } catch (e: RuntimeException) {
                Log.w(TAG, "call service microphone not added: ${e.javaClass.simpleName}")
            }
        }

        private fun appVisible(context: Context): Boolean {
            val info = ActivityManager.RunningAppProcessInfo()
            ActivityManager.getMyMemoryState(info)
            return info.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND
        }

        private fun microphoneGranted(context: Context): Boolean =
            ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
                PackageManager.PERMISSION_GRANTED
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification = buildNotification()
        if (!wanted) {
            // Released before this ran: go foreground once (required after
            // startForegroundService), then stop.
            startForegroundAs(notification, phoneCallType())
            stopSelf()
            return START_NOT_STICKY
        }
        val withMicrophone = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && microphoneGranted(this)
        if (withMicrophone && startForegroundAs(notification, phoneCallType() or microphoneType())) {
            hasMicrophone = true
        } else if (startForegroundAs(notification, phoneCallType())) {
            hasMicrophone = false
            if (withMicrophone) Log.w(TAG, "call service runs without the microphone type until the app is visible")
        } else {
            stopSelf()
            return START_NOT_STICKY
        }
        running = true
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        running = false
        hasMicrophone = false
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    /** The process died with the task swiped away: the call is gone with the isolate. */
    override fun onTaskRemoved(rootIntent: Intent?) {
        wanted = false
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    private fun startForegroundAs(notification: Notification, type: Int): Boolean =
        try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, type)
            true
        } catch (e: RuntimeException) {
            // SecurityException: the microphone type while the app is not visible (API 34+).
            Log.w(TAG, "call service foreground refused: ${e.javaClass.simpleName}")
            false
        }

    private fun phoneCallType(): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL else 0

    private fun microphoneType(): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else 0

    private fun buildNotification(): Notification {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(NotificationManager::class.java)
            if (manager?.getNotificationChannel(CHANNEL_ID) == null) {
                val channel = NotificationChannel(CHANNEL_ID, "Ongoing call", NotificationManager.IMPORTANCE_LOW).apply {
                    setSound(null, null)
                    enableVibration(false)
                    setShowBadge(false)
                }
                manager?.createNotificationChannel(channel)
            }
        }
        val open = packageManager.getLaunchIntentForPackage(packageName)
        val contentIntent = open?.let {
            PendingIntent.getActivity(
                this,
                0,
                it,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(applicationInfo.icon)
            .setContentTitle("SnowChat Call")
            .setContentText("Ongoing call")
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .apply { if (contentIntent != null) setContentIntent(contentIntent) }
            .build()
    }
}
