// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The profile-first content around the header: an about line and a join
/// date; the roles are `member_profile_roles.dart`'s. Split out of
/// `member_profile_sections.dart` to keep that file under the review budget.
///
/// Each piece is *absent* rather than present-and-empty, the same rule the
/// rest of the card follows: an account with no about line shows no about
/// row at all, not an empty one.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

const List<String> _shortMonths = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// "Joined Mar 2026", from Unix milliseconds.
String formatJoinDate(int createdAtMs) {
  final dt = DateTime.fromMillisecondsSinceEpoch(createdAtMs);
  return 'Joined ${_shortMonths[dt.month - 1]} ${dt.year}';
}

/// The member's own "About" text, labelled so it is not read as their typed
/// status, which has its own line under their name.
class MemberProfileAbout extends StatelessWidget {
  const MemberProfileAbout({super.key, required this.about});

  final String about;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        0,
        AppSpacing.s16,
        AppSpacing.s12,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 2,
        children: [
          Text(
            'ABOUT',
            style: AppText.label.copyWith(color: tokens.textSecondary),
          ),
          Text(
            about,
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
        ],
      ),
    );
  }
}

/// The join date, muted, closing the name block; the invite code a moderator
/// can see rides in its tooltip rather than a line of its own.
class MemberProfileJoined extends StatelessWidget {
  const MemberProfileJoined({
    super.key,
    required this.createdAt,
    this.inviteCode,
  });

  final int createdAt;

  /// Present only for a viewer who can manage roles; see `UserProfile.inviteCode`.
  final String? inviteCode;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final joined = Text(
      formatJoinDate(createdAt),
      maxLines: 1,
      softWrap: false,
      style: AppText.caption.copyWith(color: tokens.textSecondary),
    );
    final line = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.s4,
      children: [
        Icon(
          AppIcons.calendar,
          size: AppSizes.icon12,
          color: tokens.textSecondary,
        ),
        Flexible(child: joined),
      ],
    );
    return switch (inviteCode) {
      final code? => Tooltip(message: 'Joined with invite $code', child: line),
      null => line,
    };
  }
}
