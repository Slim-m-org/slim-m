// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call stage's notice that our own connection is breaking up.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/status_pill.dart';
import '../providers/voice_flags.dart';
import '../providers/voice_health.dart';
import 'call_notice.dart';
import 'call_tile_badges.dart';

/// The notice itself, for tests to find.
const poorConnectionBannerKey = ValueKey('poor-connection-banner');

/// Set while the health model flags our own audio, so a person whose
/// connection is the problem is told in text rather than by a corner glyph.
/// Null while all is well, and the 5 s and 10 s hysteresis is the model's own.
CallNotice? poorConnectionNotice(WidgetRef ref, CloseCallNotice close) {
  final poor = ref.watch(poorConnectionsProvider);
  final message = ref.watch(
    voiceParticipantsProvider.select((all) {
      final me = all.where((p) => p.isLocal).firstOrNull;
      if (me == null || !poor.contains(me.identity)) return null;
      return poorConnectionMessage(me);
    }),
  );
  if (message == null) return null;
  return (
    id: 'poor-connection',
    child: StatusPill(
      key: poorConnectionBannerKey,
      severity: BannerSeverity.warning,
      icon: AppIcons.connectionPoor,
      message: message,
      onDismiss: close('poor-connection'),
    ),
  );
}
