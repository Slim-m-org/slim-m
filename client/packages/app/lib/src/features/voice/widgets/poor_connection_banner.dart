// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call stage's notice that audio is breaking up and no one person is to
/// blame: our connection, this device, or a cause that cannot be told.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../widgets/status_pill.dart';
import '../providers/voice_health.dart';
import 'call_notice.dart';
import 'call_tile_badges.dart';

/// The notice itself, for tests to find.
const poorConnectionBannerKey = ValueKey('poor-connection-banner');

/// Null while all is well or the tiles carry the mark themselves; the 5 s
/// and 10 s hysteresis is the model's own.
CallNotice? poorConnectionNotice(WidgetRef ref, CloseCallNotice close) {
  final cause = ref.watch(connectionCauseProvider);
  if (cause == null ||
      cause == ConnectionCause.person ||
      cause == ConnectionCause.unclear) {
    return null;
  }
  return (
    id: 'poor-connection',
    child: StatusPill(
      key: poorConnectionBannerKey,
      severity: BannerSeverity.warning,
      icon: AppIcons.connectionPoor,
      message: '${connectionCauseText(cause)}.',
      onDismiss: close('poor-connection'),
    ),
  );
}
