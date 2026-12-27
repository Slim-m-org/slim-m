// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One direct-message row in the rail: a name on one line, inside the
/// [DmRowFrame] that opens it and carries its menu. The page that lists every
/// conversation draws a `ConversationRow` in the same frame.
///
/// The avatar carries the peer's presence dot, the same [UserAvatar] dot
/// `MemberRow` draws; `DirectMessagesSection` seeds it from the
/// deployment-wide roster, since one deployment is one community and every
/// DM peer is already a member of it. A peer not yet reported draws none.
library;

import 'package:flutter/material.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import 'dm_row_frame.dart';

class DmRow extends StatelessWidget {
  const DmRow({
    super.key,
    required this.channel,
    required this.selected,
    this.onMenuVisible,
    this.asksForCall = true,
  });

  final Channel channel;
  final bool selected;

  /// See [DmRowFrame.asksForCall].
  final bool asksForCall;

  /// Told when this row's menu opens and closes.
  final ValueChanged<bool>? onMenuVisible;

  @override
  Widget build(BuildContext context) => DmRowFrame(
    channel: channel,
    asksForCall: asksForCall,
    onMenuVisible: onMenuVisible,
    builder: _row,
  );

  Widget _row(BuildContext context, DmRowFacts facts) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final departure = facts.departure;
    return AppListRow(
      label: channel.name,
      selected: selected,
      unread: facts.indicator.unread,
      mentioned: facts.indicator.mentioned,
      muted: facts.muted || departure != null,
      labelColor: departure == null ? null : tokens.textSecondary,
      leading: DmAvatar(
        channel: channel,
        size: AppAvatarSize.s28,
        departure: departure,
      ),
      // A live call outranks the mute glyph in this one slot; unread still counts either way.
      trailing: facts.inCall
          ? Icon(
              AppIcons.startCall,
              size: AppSizes.icon16,
              color: tokens.accent,
            )
          : facts.muted
          ? Icon(
              AppIcons.notificationsOff,
              size: AppSizes.icon16,
              color: tokens.textSecondary,
            )
          : null,
      stateDescription: facts.inCall
          ? 'call in progress'
          : departure?.label.toLowerCase(),
      onTap: facts.open,
    );
  }
}
