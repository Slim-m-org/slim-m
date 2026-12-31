// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One person's call tile as the others get it, for settings to show what is being chosen.
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_rtc/rtc.dart' show VoiceParticipant;

import 'call_participant_tiles.dart';

class CallTilePreview extends StatelessWidget {
  const CallTilePreview({
    super.key,
    required this.profile,
    required this.label,
  });

  final api.UserProfile profile;

  /// What a screen reader says for the whole tile.
  final String label;

  static const double _width = 208;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    image: true,
    label: label,
    child: ExcludeSemantics(
      child: CallParticipantTile(
        width: _width,
        participant: VoiceParticipant(
          identity: profile.id,
          name: profile.displayName,
          isSpeaking: false,
          isMuted: false,
          isLocal: false,
          isScreenSharing: false,
        ),
        profile: profile,
      ),
    ),
  );
}
