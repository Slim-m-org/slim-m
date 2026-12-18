// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether this machine may offer a screen share above 60 fps.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../providers/server_info.dart';
import 'encoder_verdict.dart';
import 'space_video_limits.dart';
import 'voice_settings_controller.dart';

/// True once the hardware encoder probe has answered and acceleration is on.
final highFrameRateAvailableProvider = FutureProvider<bool>((ref) async {
  final acceleration = ref.watch(
    voiceSettingsControllerProvider.select((s) => s.hardwareAcceleration),
  );
  final space = ref.watch(
    serverInfoProvider.select((s) => s.valueOrNull?.videoLimits.codec ?? ''),
  );
  final distrusted = ref.watch(distrustedEncoderProvider);
  return highFrameRateSupported(
    space: spaceCodecPreferenceFrom(space),
    distrustedEncoder: distrusted,
    platform: currentVideoPlatform(),
    probe: await sharedHardwareEncoderProbe.probe(),
    acceleration: acceleration,
  );
});

const shareNeedsEncoderReason = 'Needs a hardware video encoder';
const shareSpaceCapReason = 'Your space limits video below this';

/// Why [rate] cannot be picked at [resolution], or null when it can.
String? shareFrameRateBlockedReason(
  ScreenShareFps rate, {
  required ScreenShareResolution resolution,
  required bool highFrameRateAvailable,
  required int spaceCapKbps,
}) {
  if (rate.value <= ScreenShareFps.fps60.value) return null;
  if (!highFrameRateAvailable) return shareNeedsEncoderReason;
  return frameRateFitsSpaceCap(
        ScreenShareQuality(resolution, rate),
        spaceCapKbps,
      )
      ? null
      : shareSpaceCapReason;
}

/// The pick the share will really use, which a blocked high rate drops to 60 fps.
ScreenShareFps effectiveShareFps(
  ScreenShareQuality chosen, {
  required bool highFrameRateAvailable,
  required int spaceCapKbps,
}) => clampShareFrameRate(
  chosen,
  highFrameRateAvailable: highFrameRateAvailable,
  spaceMaxBitrateKbps: spaceCapKbps,
).frameRate;
