// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The compact card an invite link in a message becomes: the Space's icon,
/// name, blurb and head count, with Join (or Open when this app already has
/// an account there). Draws nothing until the preview resolves.
///
/// A server this app has no account on gets its host name and a Show invite
/// button instead, and is contacted only once that is pressed.
///
/// Join goes through the same entry a tapped invite link takes, so the join
/// flow's checks all still run; the card never redeems anything itself.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsService;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart' show serverUrlProvider;
import '../../auth/widgets/invite_preview_image.dart';
import '../../members/widgets/invite_landing_card.dart' show kInviteIconSize;
import '../../../widgets/image_decode.dart';
import '../../../widgets/space_icon.dart';
import '../providers/invite_preview.dart';
import '../providers/media_preferences.dart';
import 'card_spacing.dart';

/// Widest the card is drawn, so it stays a card rather than a banner on a wide window.
const double kInviteEmbedMaxWidth = 420;

/// How long a loaded card ignores presses, so a double click on Show invite does not join.
const Duration kInviteSwapGuard = Duration(milliseconds: 500);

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
      children: [
        for (final key in keys) InviteEmbed(key: ValueKey(key), inviteKey: key),
      ],
    );
  }
}

class InviteEmbed extends ConsumerStatefulWidget {
  const InviteEmbed({super.key, required this.inviteKey});

  final InviteEmbedKey inviteKey;

  @override
  ConsumerState<InviteEmbed> createState() => _InviteEmbedState();
}

class _InviteEmbedState extends ConsumerState<InviteEmbed> {
  /// One node for whichever button the card has, so focus survives the swap.
  final _button = FocusNode(debugLabel: 'invite card button');

  /// Whether the held card has been on screen here.
  bool _held = false;

  InviteEmbedKey get inviteKey => widget.inviteKey;

  @override
  void dispose() {
    _button.dispose();
    super.dispose();
  }

  void _announce(AsyncValue<InvitePreview> next) {
    if (next.isLoading) return;
    final message = next.hasError
        ? 'Could not load this invite'
        : switch (next.requireValue) {
            UsableInvitePreview(:final community) =>
              'Invite to ${community.name} loaded',
            UnusableInvitePreview() => 'Invite expired or invalid',
          };
    unawaited(
      SemanticsService.sendAnnouncement(
        View.of(context),
        message,
        Directionality.of(context),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mayLoad = ref.watch(inviteMayLoadProvider(inviteKey));
    final preview = mayLoad
        ? ref.watch(invitePreviewProvider(inviteKey))
        : null;
    final shown = ref.watch(
      shownInvitesProvider.select((s) => s.contains(inviteKey)),
    );
    // Only a press is answered aloud; a card loading by itself stays quiet.
    if (mayLoad && shown) {
      ref.listen(invitePreviewProvider(inviteKey), (_, next) {
        _announce(next);
      });
    }
    final card = switch (preview?.valueOrNull) {
      UsableInvitePreview(:final community, :final server) => _UsableCard(
        community: community,
        server: server,
        code: inviteKey.code,
        member: ref.watch(inviteEmbedMemberProvider(inviteKey.origin)),
        focusNode: _button,
        swapped: _held,
      ),
      UnusableInvitePreview() => _CardFrame(
        icon: const SpaceIconFrame(size: kInviteIconSize),
        title: 'Invite expired or invalid',
        subtitle: _hostLabel(inviteKey),
      ),
      // Nothing is offered that the fetch would then refuse.
      null when !_offerable() => null,
      null when !mayLoad || shown => _HeldCard(
        inviteKey: inviteKey,
        loading: preview?.isLoading ?? false,
        failed: preview?.hasError ?? false,
        focusNode: _button,
      ),
      null => null,
    };
    if (card is _HeldCard) _held = true;
    if (card == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(
        top: AppSpacing.s4,
        bottom: kCardBottomGap,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: kInviteEmbedMaxWidth),
        child: card,
      ),
    );
  }

  bool _offerable() {
    final server = Uri.tryParse(inviteKey.origin);
    return server != null &&
        mayPreviewFrom(server, ref.watch(serverUrlProvider));
  }
}

/// The host and any port, as the invite dialog shows them; non-ASCII stays encoded.
String _hostLabel(InviteEmbedKey key) =>
    key.origin.replaceFirst(RegExp(r'^https?://'), '');

/// The card before anything has been asked of the server: what the link itself says.
class _HeldCard extends ConsumerWidget {
  const _HeldCard({
    required this.inviteKey,
    required this.loading,
    required this.failed,
    required this.focusNode,
  });

  final FocusNode focusNode;
  final InviteEmbedKey inviteKey;
  final bool loading;
  final bool failed;

  void _show(WidgetRef ref) {
    if (failed) {
      ref.invalidate(invitePreviewProvider(inviteKey));
    } else {
      ref
          .read(shownInvitesProvider.notifier)
          .update((shown) => {...shown, inviteKey});
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final host = _hostLabel(inviteKey);
    return _CardFrame(
      icon: const SpaceIconFrame(size: kInviteIconSize),
      title: failed ? 'Could not load this invite' : 'Space invite',
      subtitle: host,
      // A clipped host can read as a different one.
      wholeSubtitle: true,
      action: AppButton(
        label: failed ? 'Try again' : 'Show invite',
        semanticLabel: failed
            ? 'Try again to load the invite from $host'
            : 'Show invite from $host',
        size: AppButtonSize.sm,
        busy: loading,
        focusNode: focusNode,
        onPressed: () => _show(ref),
      ),
    );
  }
}

class _UsableCard extends ConsumerStatefulWidget {
  const _UsableCard({
    required this.community,
    required this.server,
    required this.code,
    required this.member,
    required this.focusNode,
    required this.swapped,
  });

  final api.InviteCommunity community;
  final Uri server;
  final String code;
  final bool member;
  final FocusNode focusNode;

  /// Whether this card took the place of the held one.
  final bool swapped;

  @override
  ConsumerState<_UsableCard> createState() => _UsableCardState();
}

class _UsableCardState extends ConsumerState<_UsableCard> {
  Timer? _guard;

  @override
  void initState() {
    super.initState();
    if (widget.swapped) _guard = Timer(kInviteSwapGuard, () {});
  }

  @override
  void dispose() {
    _guard?.cancel();
    super.dispose();
  }

  void _act() {
    if (_guard?.isActive ?? false) return;
    unawaited(ref.read(inviteEmbedActionProvider)(widget.server, widget.code));
  }

  @override
  Widget build(BuildContext context) {
    final community = widget.community;
    final member = widget.member;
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
                server: widget.server,
                fetch: (client, maxBytes) =>
                    client.fetchInviteIcon(widget.code, maxBytes: maxBytes),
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
        focusNode: widget.focusNode,
        onPressed: _act,
      ),
    );
  }
}

class _CardFrame extends StatelessWidget {
  const _CardFrame({
    required this.icon,
    required this.title,
    this.subtitle,
    this.wholeSubtitle = false,
    this.meta,
    this.online,
    this.action,
  });

  final Widget icon;
  final String title;
  final String? subtitle;

  /// Wraps [subtitle] to as many lines as it needs instead of clipping it.
  final bool wholeSubtitle;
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
                      maxLines: wholeSubtitle ? null : 2,
                      overflow: wholeSubtitle ? null : TextOverflow.ellipsis,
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
