// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
package top.npcserver.slimm

import android.media.AudioDeviceInfo

/** What [AudioFactsChannel] decides without touching the audio system. */
object AudioFactsRules {
    /** Above this no rate sounds like a phone call, matching the Dart side. */
    private const val PHONE_RATE = 16000

    private val inputTypes = setOf(
        AudioDeviceInfo.TYPE_BUILTIN_MIC,
        AudioDeviceInfo.TYPE_WIRED_HEADSET,
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
        AudioDeviceInfo.TYPE_USB_DEVICE,
        AudioDeviceInfo.TYPE_USB_HEADSET,
        AudioDeviceInfo.TYPE_BLE_HEADSET,
    )

    private val outputTypes = setOf(
        AudioDeviceInfo.TYPE_BUILTIN_EARPIECE,
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER,
        AudioDeviceInfo.TYPE_WIRED_HEADSET,
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
        AudioDeviceInfo.TYPE_USB_DEVICE,
        AudioDeviceInfo.TYPE_USB_HEADSET,
        AudioDeviceInfo.TYPE_BLE_HEADSET,
        AudioDeviceInfo.TYPE_BLE_SPEAKER,
    )

    /** Telephony, tuner and submix endpoints are not devices a person picks. */
    fun listed(type: Int, output: Boolean): Boolean = type in if (output) outputTypes else inputTypes

    /** The id flutter_webrtc's device list gives the same device. */
    fun pickerId(type: Int, id: Int, address: String, output: Boolean): String = when (type) {
        AudioDeviceInfo.TYPE_BUILTIN_MIC -> "microphone-$address"
        AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> "earpiece"
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "speaker"
        AudioDeviceInfo.TYPE_WIRED_HEADSET -> "wired-headset"
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> "bluetooth"
        else -> when {
            !output -> "$id"
            type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                type == AudioDeviceInfo.TYPE_BLE_SPEAKER -> "bluetooth"
            else -> "wired-headset"
        }
    }

    /** A list of supported rates names the real one only if it cannot be anything else in kind. */
    fun knownRate(supported: IntArray): Int? {
        val rates = supported.filter { it > 0 }.distinct()
        if (rates.size == 1) return rates.single()
        return rates.maxOrNull()?.takeIf { it <= PHONE_RATE }
    }

    fun knownChannels(supported: IntArray): Int? = supported.filter { it > 0 }.distinct().singleOrNull()

    /** The microphone Android pairs with the device the call is routed to. */
    fun inputTypeFor(communicationType: Int): Int = when (communicationType) {
        AudioDeviceInfo.TYPE_BUILTIN_EARPIECE,
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER,
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
        -> AudioDeviceInfo.TYPE_BUILTIN_MIC
        else -> communicationType
    }

    /** One entry per picker id: the one in use, else the hands-free link a call would take. */
    fun onePerId(entries: List<Map<String, Any>>): List<Map<String, Any>> =
        entries.groupBy { it["id"] }.values.map { same ->
            same.firstOrNull { it["default"] == true }
                ?: same.firstOrNull { it["type"] == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }
                ?: same.first()
        }
}
