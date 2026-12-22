// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
package top.npcserver.slimm

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/**
 * A foreground service that holds the process while attachments upload, so
 * Android does not cut the sockets once slim-m is minimized. It carries no
 * upload logic: Dart sends each progress line and the service only shows it.
 */
class UploadKeepAliveService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val text = intent?.getStringExtra(EXTRA_TEXT) ?: ""
        val percent = intent?.getIntExtra(EXTRA_PERCENT, -1) ?: -1
        ensureChannel()
        ServiceCompat.startForeground(
            this, NOTIFICATION_ID, notification(text, percent), foregroundType(),
        )
        if (pendingStarts > 0) pendingStarts--
        if (stopRequested && pendingStarts == 0) {
            stopRequested = false
            stopSelf()
        }
        return START_NOT_STICKY
    }

    /** Android 15 caps a dataSync service per day; the uploads then resume in the foreground. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        stopSelf()
    }

    private fun foregroundType(): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
        } else {
            0
        }

    private fun notification(text: String, percent: Int): Notification {
        val open = PendingIntent.getActivity(
            this, 0,
            packageManager.getLaunchIntentForPackage(packageName),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_notify)
            .setContentTitle(text)
            .setContentIntent(open)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setSilent(true)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setProgress(100, percent.coerceAtLeast(0), percent < 0)
            .build()
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Uploads", NotificationManager.IMPORTANCE_LOW),
        )
    }

    companion object {
        private const val CHANNEL_ID = "slimm_uploads"
        private const val NOTIFICATION_ID = 0x0FA1
        private const val EXTRA_TEXT = "text"
        private const val EXTRA_PERCENT = "percent"

        // Main thread only: the channel handler and onStartCommand both run there.
        private var pendingStarts = 0
        private var stopRequested = false

        /** Starts the service, or refreshes its notification when it already runs. */
        fun show(context: Context, text: String, percent: Int) {
            val intent = Intent(context, UploadKeepAliveService::class.java)
                .putExtra(EXTRA_TEXT, text)
                .putExtra(EXTRA_PERCENT, percent)
            stopRequested = false
            pendingStarts++
            try {
                ContextCompat.startForegroundService(context, intent)
            } catch (e: Exception) {
                pendingStarts--
                throw e
            }
        }

        /** A stop while a start has not reached startForeground waits for it, or Android kills the app. */
        fun hide(context: Context) {
            if (pendingStarts > 0) {
                stopRequested = true
                return
            }
            context.stopService(Intent(context, UploadKeepAliveService::class.java))
        }
    }
}
