// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
package top.npcserver.slimm

import android.media.AudioDeviceInfo
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AudioFactsRulesTest {
  @Test
  fun telephonyIsNotAMicrophoneAnyonePicks() {
    assertFalse(AudioFactsRules.listed(AudioDeviceInfo.TYPE_TELEPHONY, output = false))
    assertTrue(AudioFactsRules.listed(AudioDeviceInfo.TYPE_BLUETOOTH_SCO, output = false))
  }

  @Test
  fun idsMatchTheCallLibrarysList() {
    assertEquals("microphone-bottom", AudioFactsRules.pickerId(AudioDeviceInfo.TYPE_BUILTIN_MIC, 4, "bottom", false))
    assertEquals("bluetooth", AudioFactsRules.pickerId(AudioDeviceInfo.TYPE_BLUETOOTH_SCO, 5, "", false))
    assertEquals("bluetooth", AudioFactsRules.pickerId(AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, 6, "", true))
    assertEquals("speaker", AudioFactsRules.pickerId(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER, 2, "", true))
    assertEquals("9", AudioFactsRules.pickerId(AudioDeviceInfo.TYPE_USB_HEADSET, 9, "", false))
  }

  @Test
  fun aRateIsOnlyReportedWhenItIsNotAGuess() {
    assertEquals(48000, AudioFactsRules.knownRate(intArrayOf(48000)))
    assertEquals(16000, AudioFactsRules.knownRate(intArrayOf(8000, 16000)))
    assertNull(AudioFactsRules.knownRate(intArrayOf(16000, 48000)))
    assertNull(AudioFactsRules.knownRate(intArrayOf()))
    assertNull(AudioFactsRules.knownChannels(intArrayOf(1, 2)))
    assertEquals(1, AudioFactsRules.knownChannels(intArrayOf(1)))
  }

  @Test
  fun aSpeakerRouteRecordsOnTheBuiltInMicrophone() {
    assertEquals(AudioDeviceInfo.TYPE_BUILTIN_MIC, AudioFactsRules.inputTypeFor(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER))
    assertEquals(AudioDeviceInfo.TYPE_BLUETOOTH_SCO, AudioFactsRules.inputTypeFor(AudioDeviceInfo.TYPE_BLUETOOTH_SCO))
  }

  @Test
  fun aHeadsetOfferedTwiceKeepsTheLinkInUse() {
    val a2dp = mapOf<String, Any>("id" to "bluetooth", "type" to AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, "default" to false)
    val sco = mapOf<String, Any>("id" to "bluetooth", "type" to AudioDeviceInfo.TYPE_BLUETOOTH_SCO, "default" to false)

    assertEquals(listOf(sco), AudioFactsRules.onePerId(listOf(a2dp, sco)))
    assertEquals(listOf(a2dp + ("default" to true)), AudioFactsRules.onePerId(listOf(a2dp + ("default" to true), sco)))
  }
}
