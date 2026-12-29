// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A person's microphone, hearing and connection in a call, worded once for every surface; camera and share marks are each surface's own.
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

enum CallFact {
  connecting('Connecting'),
  reconnecting('Reconnecting'),
  muted('Muted', icon: AppIcons.micOff),
  deafened('Deafened', icon: AppIcons.headphonesOff),
  handRaised('Hand raised', icon: AppIcons.raiseHand);

  const CallFact(this.word, {this.icon});

  final String word;
  final IconData? icon;
}

/// How far a face is dimmed while this device's call does not vouch for them: probably there, but nothing says so.
const unvouchedOpacity = 0.55;

extension CallFacts on VoiceParticipant {
  /// In the order they are said. Somebody the call has not delivered yet has no known state but that.
  List<CallFact> get callFacts => switch (presence) {
    CallPresence.connecting => const [CallFact.connecting],
    _ => [
      if (presence == CallPresence.unconfirmed) CallFact.reconnecting,
      if (isMuted) CallFact.muted,
      if (isDeafened) CallFact.deafened,
      if (handRaised) CallFact.handRaised,
    ],
  };

  bool get vouchedFor => presence == CallPresence.live;

  /// "Connecting" or "Reconnecting", or null while the call vouches for them.
  String? get awayWord => switch (presence) {
    CallPresence.live => null,
    CallPresence.connecting => CallFact.connecting.word,
    CallPresence.unconfirmed => CallFact.reconnecting.word,
  };

  /// The one picture for a surface with room for one; a raised hand outranks the rest, and deafened the mute it implies.
  IconData? get callGlyph =>
      callFacts.map((fact) => fact.icon).nonNulls.lastOrNull;
}
