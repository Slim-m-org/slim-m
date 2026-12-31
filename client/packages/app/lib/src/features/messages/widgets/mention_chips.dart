// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The pills a mention in a message is drawn as: a member, somebody a copied
/// text names, a role and a channel.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../hidden_characters.dart';
import '../../../routing/routes.dart';
import '../../channels/providers/channel_by_id_provider.dart';
import '../../emoji/widgets/emoji_name_tip.dart';
import '../../members/providers/mention_names.dart';
import '../../members/providers/user_profiles.dart';
import '../../members/widgets/member_profile.dart';

/// A pill's own padding is layout width: at 4dp a side it read as a second space
/// on each side of the mention, so it stays under half a space.
const double _mentionPillInset = 2;

/// `--accent-text` on `--accent-soft`, matching the design's mention pill.
/// Not a design-system component: a mention is a message-body decoration
/// specific to this screen, not a control other surfaces reuse.
class MentionChip extends StatelessWidget {
  const MentionChip(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: _mentionPillInset),
      decoration: BoxDecoration(
        color: tokens.accentSoft,
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      foregroundDecoration: BoxDecoration(
        border: Border.all(color: tokens.mentionPillOutline),
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppText.body.copyWith(
          color: tokens.accent,
          fontWeight: AppWeights.medium,
        ),
      ),
    );
  }
}

/// The chip for `@username`, reading the member's name in this space when one
/// is known and naming the username on hover so equal names stay tellable.
/// A press opens the member's profile, as a press on an author's name does.
class UserMentionChip extends ConsumerWidget {
  const UserMentionChip(this.raw, {super.key});

  final String raw;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = raw.substring(1).toLowerCase();
    final shown = ref.watch(mentionNamesProvider.select((names) => names[key]));
    final profile = ref.watch(mentionProfileProvider(key));
    final chip = shown == null
        ? MentionChip(raw)
        : _NamedChip(shown, username: raw);
    return profile == null ? chip : _OpensProfile(profile, child: chip);
  }
}

/// A chip with a display name that tells the [username] on hover.
class _NamedChip extends StatelessWidget {
  const _NamedChip(this.name, {required this.username});

  final String name;
  final String username;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: username,
    waitDuration: emojiNameHoverRest,
    // Read as the name on screen; a separate "@username" node would be read before the message.
    excludeFromSemantics: true,
    child: MentionChip('@$name'),
  );
}

/// The chip for somebody a copied text names, by the name they have now and
/// [name] until that is known. Nobody who [isGoneProvider] says is gone is
/// drawn as one.
class CopiedMentionChip extends ConsumerWidget {
  const CopiedMentionChip({
    super.key,
    required this.userId,
    required this.name,
  });

  final String userId;
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(
      knownProfileProvider(userId).select((found) => found.profile),
    );
    if (profile == null) return MentionChip('@${drawableText(name)}');
    return _OpensProfile(
      profile,
      child: _NamedChip(profile.displayName, username: '@${profile.username}'),
    );
  }
}

/// A press on [child] opens the profile of who it names.
class _OpensProfile extends StatelessWidget {
  const _OpensProfile(this.profile, {required this.child});

  final api.UserProfile profile;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => unawaited(showMemberProfile(context, profile: profile)),
        // Still selectable so a copy keeps the mention, but pointing reads as a press.
        child: DefaultSelectionStyle.merge(
          mouseCursor: SystemMouseCursors.click,
          child: child,
        ),
      ),
    ),
  );
}

/// A `<#id>` channel mention: the channel's name as a tappable chip, or a
/// plain "#unknown-channel" when the local store has no such channel, which is
/// also what a channel this member cannot see looks like.
class ChannelMentionChip extends ConsumerWidget {
  const ChannelMentionChip({super.key, required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final channel = ref.watch(channelByIdProvider(channelId)).valueOrNull;
    final known = channel != null;
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: _mentionPillInset),
      decoration: BoxDecoration(
        color: known ? tokens.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: Text(
        '#${channel?.name ?? 'unknown-channel'}',
        style: AppText.body.copyWith(
          color: known ? tokens.accent : tokens.textSecondary,
          fontWeight: AppWeights.medium,
        ),
      ),
    );
    if (!known) return chip;
    return Semantics(
      link: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => GoRouter.of(
            context,
          ).go(Routes.channel(channelId, openChat: true)),
          // Still selectable, as a person's chip is, so a copy keeps the name.
          child: DefaultSelectionStyle.merge(
            mouseCursor: SystemMouseCursors.click,
            child: chip,
          ),
        ),
      ),
    );
  }
}
