// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The compact card an invite link in a message becomes: the Space's icon,
/// name, blurb and head count, with Join (or Open when this app already has
/// an account there). Draws nothing until the preview resolves.
///
/// Join goes through the same entry a tapped invite link takes, so the join
/// flow's checks all still run; the card never redeems anything itself.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../auth/widgets/invite_preview_image.dart';
import '../../members/widgets/invite_landing_card.dart' show kInviteIconSize;
import '../../../widgets/image_decode.dart';
import '../../../widgets/space_icon.dart';
import '../providers/invite_preview.dart';
import '../providers/media_preferences.dart';
import 'card_spacing.dart';

/// Widest the card is drawn, so it stays a card rather than a banner on a wide window.
const double kInviteEmbedMaxWidth = 420;

/// One card per invite link, under the message's own text.
class InviteEmbedList extends ConsumerWidget {
  const InviteEmbedList({super.key, required this.urls});

  final List<String> urls;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hidden =
        ref.watch(linkPreviewDisplayControllerProvider) ==
        LinkPreviewDisplay.hide;
    final keys = hidden ? const <InviteEmbedKey>[] : inviteEmbedKeys(urls);
    if (keys.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [for (final key in keys) InviteEmbed(inviteKey: key)],
    );
  }
}

class InviteEmbed extends ConsumerWidget {
  const InviteEmbed({super.key, required this.inviteKey});

  final InviteEmbedKey inviteKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preview = ref.watch(invitePreviewProvider(inviteKey)).valueOrNull;
    if (preview == null) return const SizedBox.shrink();
    final member = ref.watch(inviteEmbedMemberProvider(inviteKey.origin));
    return Padding(
      padding: const EdgeInsets.only(
        top: AppSpacing.s4,
        bottom: kCardBottomGap,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: kInviteEmbedMaxWidth),
        child: switch (preview) {
          UsableInvitePreview(:final community, :final server) => _UsableCard(
            community: community,
            server: server,
            code: inviteKey.code,
            member: member,
          ),
          UnusableInvitePreview() => _CardFrame(
            icon: const SpaceIconFrame(size: kInviteIconSize),
            title: 'Invite expired or invalid',
            subtitle: inviteKey.origin.replaceFirst(RegExp(r'^https?://'), ''),
          ),
        },
      ),
    );
  }
}

class _UsableCard extends ConsumerWidget {
  const _UsableCard({
    required this.community,
    required this.server,
    required this.code,
    required this.member,
  });

  final api.InviteCommunity community;
  final Uri server;
  final String code;
  final bool member;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = community.memberCount;
    final online = community.onlineCount;
    final meta = [
      '$count ${count == 1 ? 'member' : 'members'}',
      if (member) 'Joined',
    ].join('  -  ');
    return _CardFrame(
      icon: SpaceIconFrame(
        size: kInviteIconSize,
        child: community.iconUpdatedAt == null
            ? null
            : InvitePreviewImage(
                server: server,
                fetch: (client, maxBytes) =>
                    client.fetchInviteIcon(code, maxBytes: maxBytes),
                maxSide: decodeEdge(
                  context,
                  kInviteIconSize,
                  minRatio: 2,
                  oversample: 3,
                ),
              ),
      ),
      title: community.name,
      subtitle: community.description.isEmpty ? null : community.description,
      meta: meta,
      online: online,
      action: AppButton(
        label: member ? 'Open' : 'Join',
        size: AppButtonSize.sm,
        variant: member ? AppButtonVariant.secondary : AppButtonVariant.primary,
        onPressed: () =>
            unawaited(ref.read(inviteEmbedActionProvider)(server, code)),
      ),
    );
  }
}

class _CardFrame extends StatelessWidget {
  const _CardFrame({
    required this.icon,
    required this.title,
    this.subtitle,
    this.meta,
    this.online,
    this.action,
  });

  final Widget icon;
  final String title;
  final String? subtitle;
  final String? meta;

  /// Members online now; null draws no count.
  final int? online;
  final Widget? action;

  Widget _metaRow(AppTokens tokens, String meta) {
    final style = AppText.caption.copyWith(color: tokens.textSecondary);
    return Row(
      children: [
        Flexible(
          child: Text(
            meta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
        if (online case final online?) ...[
          const SizedBox(width: AppSpacing.s8),
          DecoratedBox(
            decoration: BoxDecoration(
              color: tokens.accent,
              shape: BoxShape.circle,
            ),
            child: const SizedBox.square(dimension: AppSpacing.s8),
          ),
          const SizedBox(width: AppSpacing.s4),
          Text('$online online', maxLines: 1, style: style),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        border: Border.all(color: tokens.borderSubtle),
        borderRadius: BorderRadius.circular(AppRadii.card),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.s12),
        child: Row(
          children: [
            icon,
            const SizedBox(width: AppSpacing.s12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.ui.copyWith(
                      color: tokens.textPrimary,
                      fontWeight: AppWeights.semi,
                    ),
                  ),
                  if (subtitle case final subtitle?)
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.caption.copyWith(
                        color: tokens.textSecondary,
                      ),
                    ),
                  if (meta case final meta?) _metaRow(tokens, meta),
                ],
              ),
            ),
            if (action case final action?) ...[
              const SizedBox(width: AppSpacing.s12),
              action,
            ],
          ],
        ),
      ),
    );
  }
}
