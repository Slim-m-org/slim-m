// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
package top.npcserver.slimm.platform

import android.app.Notification
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.core.app.Person

/**
 * Draws the ongoing-call notification: a call-style card with a running clock and Mute, Speaker and Hang up.
 *
 * It is public on the lock screen, so the channel name shows there; the buttons broadcast to
 * [CallActionReceiver], which hands them to Dart.
 */
object CallNotificationFactory {
    const val CHANNEL_ID = "call_ongoing_v1"

    fun build(context: Context, smallIcon: Int, call: Boolean, share: Boolean): Notification {
        val presentation = if (call) CallPresentation.snapshot() else null
        val builder = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(smallIcon)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(openApp(context))
        if (presentation == null) return plain(builder, call, share)
        return styled(context, builder, presentation, share)
    }

    private fun plain(builder: NotificationCompat.Builder, call: Boolean, share: Boolean): Notification {
        val text = when {
            call && share -> "In a call, sharing your screen"
            share -> "Sharing your screen"
            else -> "In a voice call"
        }
        return builder.setContentTitle("slim-m").setContentText(text).build()
    }

    private fun styled(
        context: Context,
        builder: NotificationCompat.Builder,
        call: CallPresentation.Snapshot,
        share: Boolean,
    ): Notification {
        val title = call.title.ifBlank { "Voice call" }
        builder
            .setContentTitle(title)
            .setContentText(if (share) "In a call, sharing your screen" else "In a voice call")
        call.startedAtMs?.let { builder.setWhen(it).setShowWhen(true).setUsesChronometer(true) }
        if (call.canLeave) {
            val person = Person.Builder().setName(title).setImportant(true).build()
            builder.setStyle(NotificationCompat.CallStyle.forOngoingCall(person, action(context, CallActionReceiver.ACTION_LEAVE)))
        }
        builder.addAction(0, if (call.muted) "Unmute" else "Mute", action(context, CallActionReceiver.ACTION_TOGGLE_MUTE))
        if (call.canSpeaker) {
            builder.addAction(0, if (call.speakerOn) "Earpiece" else "Speaker", action(context, CallActionReceiver.ACTION_TOGGLE_SPEAKER))
        }
        return builder.build()
    }

    private fun action(context: Context, name: String): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            name.hashCode(),
            Intent(context, CallActionReceiver::class.java).setAction(name),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    private fun openApp(context: Context): PendingIntent =
        PendingIntent.getActivity(
            context,
            CallForegroundService.NOTIFICATION_ID,
            IncomingCallNotifier.openAppIntent(context),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
}
