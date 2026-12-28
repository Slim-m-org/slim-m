// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sections a member profile composes from, split out of
/// `member_profile.dart` when the moderation half took that file past the
/// review budget.
///
/// Each is a whole section or nothing. That is the design's own rule: a
/// section you have no rights or context for is *absent*, never
/// present-and-disabled, which is what keeps a plain member's profile to two
/// verbs instead of a wall of greyed rows.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../move_server/providers/move_server_words.dart';
import '../providers/profile_card_layout.dart';
import '../providers/status_text.dart';
import 'member_handle_line.dart';
import 'member_moderation_gates.dart' show timeoutActive;
import 'member_profile_identity.dart';
import 'member_profile_status_line.dart';
import 'user_avatar.dart';
import 'profile_colour.dart';
import 'role_color.dart';

/// Avatar with its presence dot, name, handle, the status they typed, and the
/// join date. Someone whose display name is only their username shows it once.
class MemberProfileHeader extends ConsumerWidget {
  const MemberProfileHeader({
    super.key,
    required this.profile,
    required this.isSelf,
    required this.inCallTogether,
    this.callChannelName,
    this.inviteCode,
  });

  final api.UserProfile profile;
  final bool isSelf;
  final bool inCallTogether;

  /// The invite they joined with, shown to a moderator in the join date's tooltip.
  final String? inviteCode;

  /// Refines the shared-call line to name the room. Absent where the caller
  /// does not have the name to hand - the voice screen reads its channel from
  /// a database stream rather than holding it - and then the line reads "in
  /// this call with you", which is unambiguous from inside the call anyway.
  final String? callChannelName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final timedOut = timeoutActive(profile.timedOutUntil);
    final secondary = AppText.caption.copyWith(color: tokens.textSecondary);
    final beside =
        ref.watch(profileCardLayoutProvider) == ProfileCardLayout.menu;
    final pronouns = profile.pronouns;
    final accountName = _nameUnderNickname(profile);

    final nameStyle = AppText.body.copyWith(
      color:
          memberNameColor(profile, tokens.surfaceRaised) ?? tokens.textPrimary,
      fontWeight: AppWeights.semi,
    );
    final handleOnly = _namedByHandle(profile);
    final handleLine = MemberHandleLine(
      username: profile.username,
      extras: [if (!beside) ?pronouns],
      style: secondary,
      nameStyle: handleOnly ? nameStyle : null,
      name: profile.displayName.trim(),
    );

    final statusText = ref.watch(
      statusTextProvider((userId: profile.id, snapshot: profile.statusText)),
    );
    final tag = isSelf
        ? 'You'
        : profile.isImported
        ? cameFrom(profile)
        : profile.trial
        ? 'Trial'
        : null;
    final plainName = handleOnly
        ? handleLine
        // The avatar above already announces the name, with presence.
        : ExcludeSemantics(
            child: Text(
              profile.displayName,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: nameStyle,
            ),
          );
    final names = <Widget>[
      if (tag == null)
        plainName
      else
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: AppSpacing.s8,
          children: [
            Flexible(child: plainName),
            AppBadge(variant: AppBadgeVariant.tag, label: tag),
          ],
        ),
      if (!handleOnly) handleLine,
      // Beside the picture the handle needs the whole line.
      if (beside && pronouns != null) Text(pronouns, style: secondary),
      // On its own line: beside the handle it had half the row and was cut to a few letters.
      if (accountName != null)
        Text(
          'Account name: $accountName',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: secondary,
        ),
    ];

    final avatar = SizedBox(
      key: const Key('member-profile-avatar-slot'),
      height: beside ? _avatarSlotBeside : _avatarSlot,
      width: _avatarSide,
      child: OverflowBox(
        alignment: Alignment.bottomLeft,
        minWidth: 0,
        minHeight: 0,
        maxHeight: _avatarSide,
        child: _avatar(tokens, timedOut: timedOut),
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        spacing: 2,
        children: [
          // The avatar rises over the banner's lower edge; the name stays below it.
          if (beside)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: AppSpacing.s8,
              children: [
                avatar,
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.s4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: names,
                    ),
                  ),
                ),
              ],
            )
          else ...[
            avatar,
            const SizedBox(height: AppSpacing.s4),
            ...names,
          ],
          if (inCallTogether) _callLine(tokens),
          if (beside) const SizedBox(height: 2),
          _statusAndJoined(context, statusText),
        ],
      ),
    );
  }

  Widget _avatar(AppTokens tokens, {required bool timedOut}) {
    // Its own node: on the settings preview the card's texts would otherwise run into the name and repeat it.
    return Semantics(
      container: true,
      child: Opacity(
        // The avatar only, never the text, which would cost its contrast.
        opacity: timedOut ? 0.7 : 1,
        child: DecoratedBox(
          // Sheet-coloured, so the avatar reads as cut out of the banner it overlaps.
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: tokens.surfaceRaised, width: _avatarGap),
          ),
          child: Padding(
            padding: const EdgeInsets.all(_avatarGap),
            child: UserAvatar.known(
              userId: profile.id,
              avatarUpdatedAt: profile.avatarUpdatedAt,
              profileColour: profileColourOfUser(profile),
              name: profile.displayName,
              size: AppAvatarSize.s56,
              presence: true,
              surfaceColor: tokens.surfaceRaised,
              // The ring here means "in a call with you", so the name says that.
              speaking: inCallTogether,
              // The profile colour; absent on an older server reads as no ring.
              ringColor: inCallTogether
                  ? null
                  : profileRingColour(profile, tokens.surfaceRaised),
              speakingLabel: 'in a call with you',
            ),
          ),
        ),
      ),
    );
  }

  Widget _callLine(AppTokens tokens) => _belowHandle(
    Row(
      children: [
        Icon(AppIcons.speaker, size: 12, color: tokens.accent),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            callChannelName == null
                ? 'in this call with you'
                : 'in $callChannelName with you',
            overflow: TextOverflow.ellipsis,
            style: AppText.caption.copyWith(color: tokens.accent),
          ),
        ),
      ],
    ),
  );

  /// One line while both fit; a longer status takes its own, over the date.
  Widget _statusAndJoined(BuildContext context, String? statusText) {
    final statusLine = statusText != null || isSelf
        ? MemberProfileStatusLine(statusText: statusText, editable: isSelf)
        : null;
    // Your own status is a button, so on touch the gap below belongs to its reach.
    final target = isSelf && AppTouchTargets.of(context);
    return Container(
      constraints: BoxConstraints(
        minHeight: target ? AppSizes.rowTouch + 2 : 0,
      ),
      padding: EdgeInsets.only(top: 2, bottom: target ? 0 : AppSpacing.s12),
      child: Wrap(
        // Your own line ends in the room its hidden pencil keeps.
        spacing: isSelf && !target ? AppSpacing.s4 : AppSpacing.s12,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (statusLine != null)
            AppTouchHitArea(
              touch: isSelf ? null : false,
              alignment: Alignment.topLeft,
              child: statusLine,
            ),
          if (!profile.isImported)
            // Lets a press through to your own status line.
            IgnorePointer(
              ignoring: target,
              child: MemberProfileJoined(
                createdAt: profile.createdAt,
                inviteCode: inviteCode,
              ),
            ),
        ],
      ),
    );
  }
}

/// The call line sits a little further from the handle than the name block's own spacing.
Widget _belowHandle(Widget line) =>
    Padding(padding: const EdgeInsets.only(top: 2), child: line);

/// No display name of their own: the server fills it with the username.
/// The account's own name when a nickname hides it everywhere else, or null
/// when there is no nickname or it only repeats that name.
String? _nameUnderNickname(api.UserProfile profile) {
  final nickname = profile.nickname?.trim();
  final own = profile.accountDisplayName?.trim();
  if (nickname == null || own == null || own.isEmpty) return null;
  return nickname.toLowerCase() == own.toLowerCase() ? null : own;
}

bool _namedByHandle(api.UserProfile profile) =>
    profile.displayName.trim().toLowerCase() == profile.username.toLowerCase();

/// The sheet-coloured border that separates the avatar from the banner behind it.
const double _avatarGap = 3;

/// The avatar with its border on both sides.
const double _avatarSide = AppAvatarSize.s56 + 4 * _avatarGap;

/// The avatar's height below the banner's lower edge: half of it plus its border.
const double _avatarSlot = AppAvatarSize.s56 / 2 + _avatarGap;

/// The same with the name beside it, which hides less of a lower banner.
const double _avatarSlotBeside = 46;

/// The timed-out banner: amber rather than red, because it expires on its own
/// and the error grammar reserves red for something that needs acting on.
///
/// Says exactly what is restricted rather than only that something is, and
/// offers "Lift" only to somebody who can actually lift it. A member without
/// that right still sees the badge: why they cannot hear from someone is
/// information they are entitled to.
class MemberTimeoutBadge extends StatelessWidget {
  const MemberTimeoutBadge({super.key, required this.until, this.onLift});

  /// Unix milliseconds.
  final int until;
  final VoidCallback? onLift;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final remaining = DateTime.fromMillisecondsSinceEpoch(
      until,
    ).difference(DateTime.now());

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        0,
        AppSpacing.s16,
        AppSpacing.s12,
      ),
      child: AppCallout(
        icon: AppIcons.clock,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text.rich(
                    TextSpan(
                      children: [
                        const TextSpan(text: 'Timed out - '),
                        TextSpan(
                          text: formatRemaining(remaining),
                          style: AppText.code.copyWith(
                            color: tokens.warnText,
                            fontSize: 12,
                          ),
                        ),
                        const TextSpan(text: ' remaining'),
                      ],
                    ),
                    style: AppText.caption.copyWith(color: tokens.warnText),
                  ),
                  Text(
                    'Can read messages and view the canvas; '
                    "can't draw, send messages, or join voice.",
                    style: AppText.caption.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            if (onLift != null)
              Padding(
                padding: const EdgeInsets.only(left: AppSpacing.s8),
                child: AppButton(
                  label: 'Lift',
                  variant: AppButtonVariant.ghost,
                  size: AppButtonSize.sm,
                  onPressed: onLift,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The lengths every timeout chooser offers, so no surface drifts from another.
const timeoutDurationOptions = <(String, Duration)>[
  ('5m', Duration(minutes: 5)),
  ('1h', Duration(hours: 1)),
  ('24h', Duration(hours: 24)),
  ('7d', Duration(days: 7)),
];

/// The inline timeout durations from the design: one tap, no dialog.
///
/// A dialog for "5 minutes" would be a confirmation step for something that
/// undoes itself, and the undo lives on the resulting badge rather than in a
/// toast that floats away.
///
/// Two separate defects made this unreadable in the member pane, which at
/// 236px is the narrowest surface it appears on. Both showed in one
/// screenshot, as two of the four durations rendering as empty boxes.
///
/// The buttons were four [Expanded] in a [Row]. Expanded makes each child's
/// width the row's decision rather than the label's, so at that width every
/// button was narrower than its own padding plus text and every label was
/// clipped to a fixed 16px - measured, and identical for `5m` and `24h` alike.
/// No overflow was reported for this, because Expanded forces the fit. A
/// [Wrap] lets each take the width it needs and fall to a second line when
/// there isn't any; a wider profile sheet still fits them on one.
///
/// Separately, the header's [Text] sat in a [Row] with no [Flexible], so that
/// row wanted 46px more than the pane had and reported a real overflow. That
/// one is independent of the buttons and shows at this width alone.
///
/// `timeout_chips_width_test.dart` pins both: nothing overflows, and a
/// three-character label stays wider than a two-character one.
class TimeoutDurationChips extends StatelessWidget {
  const TimeoutDurationChips({
    super.key,
    required this.onChosen,
    this.padding = const EdgeInsets.fromLTRB(10, 4, 10, 10),
  });

  final void Function(Duration) onChosen;

  /// The member menu insets it to sit with its rows; a card that aligns it to its buttons passes zero.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                AppIcons.clock,
                size: AppSizes.icon16,
                color: tokens.textSecondary,
              ),
              const SizedBox(width: AppSpacing.s8),
              // Flexible, or this runs 46px past the member pane; see the class doc.
              Flexible(
                child: Text(
                  'Time out for...',
                  style: AppText.ui.copyWith(color: tokens.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.s8),
          Wrap(
            spacing: AppSpacing.s8,
            runSpacing: AppSpacing.s8,
            children: [
              for (final (label, duration) in timeoutDurationOptions)
                AppButton(
                  label: label,
                  variant: AppButtonVariant.secondary,
                  size: AppButtonSize.sm,
                  semanticLabel: 'Time out for $label',
                  onPressed: () => onChosen(duration),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
