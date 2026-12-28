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

/// Finds the About block in tests.
const memberProfileAboutKey = Key('member-profile-about');

/// The member's own "About" text, labelled so it is not read as their typed
/// status, which has its own line under their name. [onEdit] makes the block
/// open the field it is edited in; with no text it is a prompt to write one.
class MemberProfileAbout extends StatelessWidget {
  const MemberProfileAbout({super.key, required this.about, this.onEdit});

  final String about;

  /// Opens the field this text is edited in; null where that is done elsewhere.
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final onEdit = this.onEdit;
    final block = SizedBox(
      width: double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 2,
        children: [
          if (about.isNotEmpty)
            Text(
              'ABOUT',
              style: AppText.label.copyWith(color: tokens.textSecondary),
            ),
          Text(
            about.isEmpty ? 'Write a short bio' : about,
            style: AppText.caption.copyWith(
              color: tokens.textSecondary,
              fontStyle: about.isEmpty ? FontStyle.italic : null,
            ),
          ),
        ],
      ),
    );
    return Padding(
      key: memberProfileAboutKey,
      padding: const EdgeInsets.fromLTRB(_aboutInset, 0, _aboutInset, 6),
      child: onEdit == null
          ? Padding(padding: _aboutPadding, child: block)
          : Tooltip(
              message: 'Edit about',
              excludeFromSemantics: true,
              child: Semantics(
                container: true,
                button: true,
                hint: 'Edit about',
                child: InkWell(
                  borderRadius: BorderRadius.circular(AppRadii.control),
                  onTap: onEdit,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: AppTouchTargets.of(context)
                          ? AppSizes.rowTouch
                          : 0,
                    ),
                    child: Padding(padding: _aboutPadding, child: block),
                  ),
                ),
              ),
            ),
    );
  }
}

/// The hover tint reaches past the text by [_aboutPadding], as a menu row's does.
const double _aboutInset = 6;
const _aboutPadding = EdgeInsets.fromLTRB(
  AppSpacing.s16 - _aboutInset,
  0,
  AppSpacing.s16 - _aboutInset,
  6,
);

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
