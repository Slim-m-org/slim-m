// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Says when the server's list of who is in the call disagrees with what this device's call delivered.
library;

import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/status_pill.dart';
import '../providers/call_roster_gap.dart';
import 'call_notice.dart';

/// What the notice says about [pending]; null when nobody is pending.
String? pendingPeersLine(List<PendingPeer> pending) => switch (pending) {
  [] => null,
  [final one] => '${one.name} is in the call but not connected to you yet.',
  [final a, final b] =>
    '${a.name} and ${b.name} are in the call but not connected to you yet.',
  _ => '${pending.length} people are in the call but not connected to you yet.',
};

/// The server lost this device while its call still looks fine here.
const CallNotice lostByServerNotice = (
  id: 'lost-by-server',
  child: StatusPill(
    severity: BannerSeverity.warning,
    icon: AppIcons.connectionPoor,
    message: 'The call server lost you. Others may not hear you right now.',
  ),
);

/// People the server lists who have not reached this device yet; null with nobody pending.
CallNotice? pendingPeersNotice(
  List<PendingPeer> pending,
  CloseCallNotice close,
) {
  final message = pendingPeersLine(pending);
  if (message == null) return null;
  final id = 'pending:$message';
  return (
    id: id,
    child: StatusPill(
      severity: BannerSeverity.warning,
      icon: AppIcons.connectionPoor,
      message: message,
      onDismiss: close(id),
    ),
  );
}
