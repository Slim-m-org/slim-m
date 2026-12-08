// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
package top.npcserver.slimm

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * The Dart side's handle on [UploadKeepAliveService]: `show` starts or
 * updates it, `hide` ends it. Android refuses to start a foreground service
 * from a background app, so a refusal answers false and the uploads simply
 * carry on in-process.
 */
class UploadKeepAliveChannel(private val context: Context) {
    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "show" -> {
                    val text = call.argument<String>("text") ?: ""
                    val percent = call.argument<Int>("percent") ?: -1
                    result.success(runCatching { UploadKeepAliveService.show(context, text, percent) }.isSuccess)
                }
                "hide" -> {
                    UploadKeepAliveService.hide(context)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    companion object {
        private const val CHANNEL = "top.npcserver.slimm/upload_keep_alive"
    }
}
