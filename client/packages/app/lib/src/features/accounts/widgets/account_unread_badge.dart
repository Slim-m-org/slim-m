// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a server has waiting: a mention count, or a dot for plain unread.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/count_pill.dart';
import '../providers/account_unread.dart';

class AccountUnreadBadge extends StatelessWidget {
  const AccountUnreadBadge({super.key, required this.unread});

  final AccountUnread unread;

  static const Key countKey = Key('account_unread_count');
  static const Key dotKey = Key('account_unread_dot');

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    if (unread.mentions > 0) {
      return Semantics(
        label: '${unread.mentions} mentions',
        excludeSemantics: true,
        child: CountPill(unread.mentions, key: countKey),
      );
    }
    if (!unread.any) return const SizedBox.shrink();
    return Semantics(
      label: 'Unread messages',
      excludeSemantics: true,
      child: KeyedSubtree(
        key: dotKey,
        child: AppListRow.indicatorDot(
          mentioned: false,
          color: tokens.textPrimary,
        ),
      ),
    );
  }
}
