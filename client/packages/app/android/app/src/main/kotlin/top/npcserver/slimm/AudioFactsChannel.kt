// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
package top.npcserver.slimm

import android.content.Context
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

/**
 * Answers `slimm/audio_facts` `read` with the devices `AudioManager` lists.
 * It only reads, so it needs no permission and leaves routing to the call.
 */
class AudioFactsChannel(private val context: Context) {
    /** What the running capture reports about its device, which beats what the device supports. */
    private data class Live(val device: AudioDeviceInfo, val rate: Int, val channels: Int)

    fun attach(messenger: BinaryMessenger) {
        // Each query is a call into the audio server, which must not hold up a frame.
        val queue = messenger.makeBackgroundTaskQueue()
        MethodChannel(messenger, CHANNEL, StandardMethodCodec.INSTANCE, queue).setMethodCallHandler { call, result ->
            when (call.method) {
                "read" -> result.success(read())
                else -> result.notImplemented()
            }
        }
    }

    private fun read(): Map<String, Any> {
        val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return emptyMap()
        val routed = communicationDevice(audio)
        val live = liveCapture(audio)
        val inputs = audio.getDevices(AudioManager.GET_DEVICES_INPUTS)
        val inUse = live?.device?.id
            ?: inputs.firstOrNull { routed != null && it.type == AudioFactsRules.inputTypeFor(routed.type) }?.id
        return mapOf(
            "inputs" to entries(inputs, output = false, inUse = inUse, live = live),
            "outputs" to entries(
                audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS),
                output = true,
                inUse = routed?.id,
                live = null,
            ),
        )
    }

    /** Below Android 12 the only route that can be read back is the hands-free one. */
    private fun communicationDevice(audio: AudioManager): AudioDeviceInfo? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) return audio.communicationDevice
        @Suppress("DEPRECATION")
        if (!audio.isBluetoothScoOn) return null
        return audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            .firstOrNull { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }
    }

    /** Null unless every recording on the phone agrees on one device. */
    private fun liveCapture(audio: AudioManager): Live? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return null
        val recordings = audio.activeRecordingConfigurations
        val device = recordings.mapNotNull { it.audioDevice }.distinctBy { it.id }.singleOrNull() ?: return null
        val format = recordings.first { it.audioDevice?.id == device.id }.format
        return Live(device, format.sampleRate, format.channelCount)
    }

    private fun entries(
        devices: Array<AudioDeviceInfo>,
        output: Boolean,
        inUse: Int?,
        live: Live?,
    ): List<Map<String, Any>> = AudioFactsRules.onePerId(
        devices.filter { AudioFactsRules.listed(it.type, output) }.map { device ->
            val address = if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) "" else device.address
            val running = live?.takeIf { it.device.id == device.id }
            val rate = running?.rate?.takeIf { it > 0 } ?: AudioFactsRules.knownRate(device.sampleRates)
            val channels = running?.channels?.takeIf { it > 0 }
                ?: AudioFactsRules.knownChannels(device.channelCounts)
            buildMap {
                put("id", AudioFactsRules.pickerId(device.type, device.id, address, output))
                put("default", device.id == inUse)
                put("name", device.productName.toString())
                put("type", device.type)
                if (rate != null) put("rate", rate)
                if (channels != null) put("channels", channels)
            }
        },
    )

    private companion object {
        const val CHANNEL = "slimm/audio_facts"
    }
}
