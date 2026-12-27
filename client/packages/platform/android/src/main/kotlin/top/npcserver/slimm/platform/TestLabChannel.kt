// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
package top.npcserver.slimm.platform

import android.content.Context
import android.os.Build
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

private const val CHANNEL_NAME = "top.npcserver.slimm/test_lab"

/** Answers whether this is one of Google's test devices; see `test_lab_channel.dart`. */
class TestLabChannel(context: Context, messenger: BinaryMessenger) {
    private val resolver = context.contentResolver
    private val channel = MethodChannel(messenger, CHANNEL_NAME)

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "isTestLab" -> result.success(isMarked() || isEmulator())
                else -> result.notImplemented()
            }
        }
    }

    private fun isMarked() = Settings.System.getString(resolver, "firebase.test.lab") == "true"

    /** Play's pre-launch runs use Google's emulator images and do not all carry the mark. */
    private fun isEmulator() = Build.MODEL.startsWith("sdk_gphone")

    fun dispose() = channel.setMethodCallHandler(null)
}
