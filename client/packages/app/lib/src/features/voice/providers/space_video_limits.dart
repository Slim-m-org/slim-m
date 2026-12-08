// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The space's video limits as a sender applies them, from the unauthenticated `GET /version`.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart'
    show LogTag, SpaceVideoLimits, reportFailure;
import 'package:slimm_rtc/rtc.dart' show SpaceCodecPreference;

import '../../../providers/providers.dart';

/// The wire name's preference; an unknown name reads as auto so a newer server never breaks a sender.
SpaceCodecPreference spaceCodecPreferenceFrom(String wire) => switch (wire) {
  'software' => SpaceCodecPreference.software,
  'h264' => SpaceCodecPreference.h264,
  _ => SpaceCodecPreference.auto,
};

/// The limits, or null when the server cannot say, so a caller keeps what it last knew.
Future<SpaceVideoLimits?> fetchSpaceVideoLimits(Ref ref) async {
  if (!ref.read(sessionProvider).isSignedIn) return null;
  try {
    return (await ref.read(apiProvider).version()).videoLimits;
  } on Object catch (error, stack) {
    reportFailure(LogTag.voice, "read the server's video limits", error, stack);
    return null;
  }
}
