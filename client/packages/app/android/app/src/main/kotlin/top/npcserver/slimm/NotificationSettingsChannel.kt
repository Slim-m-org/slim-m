// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
package top.npcserver.slimm

import android.app.Activity
import android.content.Intent
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Opens slim-m's page in Android's notification settings, for the banner that
 * says notifications are blocked. Answers false when the system refuses.
 */
class NotificationSettingsChannel(private val activity: Activity) {
    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "open" -> result.success(runCatching { open() }.isSuccess)
                else -> result.notImplemented()
            }
        }
    }

    private fun open() {
        val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
            .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName)
        activity.startActivity(intent)
    }

    companion object {
        private const val CHANNEL = "top.npcserver.slimm/notification_settings"
    }
}
