// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
package top.npcserver.slimm.platform

import android.Manifest
import android.app.Notification
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import androidx.core.app.NotificationChannelCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat

/**
 * Keeps the process allowed to capture the microphone, the camera and the
 * screen while the app is in the background during a call.
 *
 * One service covers all three because a process may only have one
 * foreground notification per service; the declared types are recomputed
 * from [EXTRA_CALL], [EXTRA_CAMERA] and [EXTRA_SHARE] on every start, so a
 * camera toggle or a screen share changes the type without a second service.
 */
class CallForegroundService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val call = intent?.getBooleanExtra(EXTRA_CALL, false) ?: false
        val camera = intent?.getBooleanExtra(EXTRA_CAMERA, false) ?: false
        val share = intent?.getBooleanExtra(EXTRA_SHARE, false) ?: false
        if (!call && !share) {
            stopSelf()
            return START_NOT_STICKY
        }
        val entered = fallbackChain(call, camera, share).firstOrNull { (withCamera, withShare) ->
            enterForeground(call, withCamera, withShare)
        }
        if (entered == null) {
            satisfyStartContract(call)
            stopSelf()
        }
        shareStarts.settle(intent?.getIntExtra(EXTRA_START, 0) ?: 0, entered?.second == true)
        return START_NOT_STICKY
    }

    /** A service started with startForegroundService must call startForeground in time, even when it is about to stop. */
    private fun satisfyStartContract(call: Boolean) {
        ensureChannel(this)
        try {
            val notification = buildNotification(call, false)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (error: RuntimeException) {
            Log.w(TAG, "Could not satisfy the foreground start contract", error)
        }
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        stopSelf()
    }

    private fun enterForeground(call: Boolean, camera: Boolean, share: Boolean): Boolean {
        ensureChannel(this)
        val notification = buildNotification(call, share)
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val type = resolveType(this, call, camera, share)
                if (type == 0) return false
                startForeground(NOTIFICATION_ID, notification, type)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            true
        } catch (error: RuntimeException) {
            // Android 14 refuses a type whose permission or consent is missing, and any start from the background.
            Log.w(TAG, "Could not enter the foreground", error)
            false
        }
    }

    private fun buildNotification(call: Boolean, share: Boolean): Notification {
        shownCall = call
        shownShare = share
        return CallNotificationFactory.build(this, smallIcon(this), call, share)
    }

    override fun onDestroy() {
        shownCall = false
        shownShare = false
        super.onDestroy()
    }

    companion object {
        const val EXTRA_CALL = "call"
        const val EXTRA_CAMERA = "camera"
        const val EXTRA_SHARE = "share"
        private const val EXTRA_START = "start"
        private const val SHARE_START_LIMIT_MS = 5000L
        const val CHANNEL_ID = CallNotificationFactory.CHANNEL_ID
        const val NOTIFICATION_ID = 0x51a1
        private const val TAG = "SlimmCallService"

        private val shareStarts = ServiceStartAnswers { deadline ->
            Handler(Looper.getMainLooper()).postDelayed(deadline, SHARE_START_LIMIT_MS)
        }

        /** What the running service last drew, so a presentation change can redraw it in place. */
        @Volatile
        private var shownCall = false

        @Volatile
        private var shownShare = false

        /** Draws the notification again from the current presentation; nothing when no service runs. */
        fun redraw(context: Context) {
            if (!shownCall && !shownShare) return
            val notification = CallNotificationFactory.build(context, smallIcon(context), shownCall, shownShare)
            try {
                NotificationManagerCompat.from(context).notify(NOTIFICATION_ID, notification)
            } catch (error: SecurityException) {
                Log.w(TAG, "Could not redraw the call notification", error)
            }
        }

        /**
         * The foreground service types this start may declare. A type is
         * dropped, not failed, when its runtime permission is not held,
         * because Android 14 throws on a declared type without its permission.
         */
        fun resolveType(context: Context, call: Boolean, camera: Boolean, share: Boolean): Int {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return 0
            var type = 0
            if (call && granted(context, Manifest.permission.RECORD_AUDIO)) {
                type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            }
            if (call && camera && granted(context, Manifest.permission.CAMERA)) {
                type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
            }
            if (share) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            return type
        }

        private fun granted(context: Context, permission: String): Boolean =
            ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

        fun ensureChannel(context: Context) {
            val channel = NotificationChannelCompat.Builder(
                CHANNEL_ID,
                NotificationManagerCompat.IMPORTANCE_LOW,
            )
                .setName("Ongoing call")
                .setDescription("Shown while you are in a call or sharing your screen.")
                .build()
            NotificationManagerCompat.from(context).createNotificationChannel(channel)
        }

        private fun smallIcon(context: Context): Int {
            val resId = context.resources.getIdentifier("ic_stat_notify", "drawable", context.packageName)
            return if (resId != 0) resId else context.applicationInfo.icon
        }

        /**
         * The camera and share bits to try in order, each step dropping one, so a
         * type Android refuses leaves the service on the one it already held.
         */
        fun fallbackChain(call: Boolean, camera: Boolean, share: Boolean): List<Pair<Boolean, Boolean>> {
            val steps = mutableListOf(camera to share)
            if (call && camera && share) steps.add(false to true)
            if (camera && call) steps.add(false to share)
            if (share && call) steps.add(camera to false)
            if (call && (camera || share)) steps.add(false to false)
            return steps.distinct()
        }

        /**
         * Whether Android took the start; false means nothing could start and the caller must retry later.
         * [onShareReady] hears once whether the service holds the screen type: a capture asked for before that is refused.
         */
        fun update(
            context: Context,
            call: Boolean,
            camera: Boolean,
            share: Boolean,
            onShareReady: ((Boolean) -> Unit)? = null,
        ): Boolean {
            val intent = Intent(context, CallForegroundService::class.java)
                .putExtra(EXTRA_CALL, call)
                .putExtra(EXTRA_CAMERA, camera)
                .putExtra(EXTRA_SHARE, share)
            if (!call && !share) {
                context.stopService(intent)
                return true
            }
            if (resolveType(context, call, camera, share) == 0 && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                context.stopService(intent)
                return false
            }
            val start = if (share && onShareReady != null) shareStarts.expect(onShareReady) else 0
            return try {
                ContextCompat.startForegroundService(context, intent.putExtra(EXTRA_START, start))
                true
            } catch (error: RuntimeException) {
                Log.w(TAG, "Could not start the call service", error)
                shareStarts.settle(start, false)
                false
            }
        }
    }
}
