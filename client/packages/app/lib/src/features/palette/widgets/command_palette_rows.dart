// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The command palette's visual parts, shared by the floating card and the
/// compact sheet so both widths draw identical rows: section headers, the
/// four row kinds, the footer and the search field's Esc keycap.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;

import '../../messages/providers/message_search.dart'
    show matchedAttachmentName, matchedVoiceTranscript;
import '../../messages/providers/message_search_query.dart';
import '../../messages/providers/posted_as.dart';

import 'package:slimm_design_system/design_system.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/providers.dart' show sessionProvider;

import 'package:slimm_data/data.dart';

import '../../channels/widgets/channel_kind_icon.dart';
import '../../channels/widgets/group_avatar_stack.dart';
import 'command_palette_items.dart';
import 'palette_filter_suggestions.dart' show PaletteFilterRowBody;
import 'palette_highlight.dart';
import 'palette_message_text.dart';
import 'palette_person_body.dart';
import 'palette_transcript_items.dart' show PaletteTranscriptBody;
import '../../messages/widgets/message_row_identity.dart' show formatMessageDay;

export 'palette_highlight.dart' show paletteHighlightSpans;

/// How far a row's content sits in from its edge, which a section header
/// shares so the two start on one line.
const double paletteRowInset = 10;

/// An uppercase mono section name with its right-aligned result count, when it
/// has one worth showing.
class PaletteSectionHeader extends StatelessWidget {
  const PaletteSectionHeader({super.key, required this.label, this.count});

  final String label;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final style = AppText.code.copyWith(
      fontSize: AppText.micro.fontSize,
      letterSpacing: AppText.micro.fontSize! * 0.06,
      color: tokens.textSecondary,
    );
    return Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          paletteRowInset,
          AppSpacing.s12,
          paletteRowInset,
          AppSpacing.s4,
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label.toUpperCase(),
                semanticsLabel: label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
            if (count case final count?)
              Text('$count', style: style.copyWith(color: tokens.textDisabled)),
          ],
        ),
      ),
    );
  }
}

/// One tappable palette row: the highlight fill, the current-channel accent
/// bar on the left and the Enter keycap on the highlighted row.
class PaletteRowShell extends StatefulWidget {
  const PaletteRowShell({
    super.key,
    required this.child,
    required this.highlighted,
    required this.touch,
    required this.onTap,
    this.current = false,
    this.semanticLabel,
  });

  final Widget child;
  final bool highlighted;
  final bool touch;
  final bool current;
  final VoidCallback onTap;
  final String? semanticLabel;

  @override
  State<PaletteRowShell> createState() => _PaletteRowShellState();
}

class _PaletteRowShellState extends State<PaletteRowShell> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final keycap = widget.highlighted && !widget.touch;
    return Semantics(
      button: true,
      selected: widget.highlighted,
      label: widget.semanticLabel,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Stack(
            children: [
              Container(
                constraints: BoxConstraints(
                  minHeight: widget.touch
                      ? AppSizes.rowTouch
                      : AppSizes.controlLg,
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: paletteRowInset,
                  vertical: AppSpacing.s4,
                ),
                decoration: BoxDecoration(
                  color: widget.highlighted || _hovered
                      ? tokens.surfaceSunken
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(AppRadii.control),
                ),
                child: Row(
                  spacing: AppSpacing.s12,
                  children: [
                    Expanded(child: ExcludeSemantics(child: widget.child)),
                    if (keycap) const PaletteEnterKeycap(),
                  ],
                ),
              ),
              if (widget.current)
                Positioned(
                  left: 0,
                  top: AppSpacing.s4,
                  bottom: AppSpacing.s4,
                  child: Container(
                    key: const Key('palette-current-bar'),
                    width: 3,
                    decoration: BoxDecoration(
                      color: tokens.accent,
                      borderRadius: BorderRadius.circular(AppRadii.full),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Draws [item] by its kind, with [query] bolded wherever it matched.
class PaletteResultRow extends StatelessWidget {
  const PaletteResultRow({
    super.key,
    required this.item,
    required this.query,
    required this.highlighted,
    required this.touch,
    required this.onTap,
    this.knownUsernames = const {},
    this.knownRoleNames = const {},
    this.customEmoji = const {},
  });

  final PaletteResultItem item;
  final String query;
  final bool highlighted;
  final bool touch;
  final VoidCallback onTap;

  /// See `MessageBody`: what a message hit's mentions and emoji resolve
  /// against. Left empty, they read as the plain text that was typed.
  final Set<String> knownUsernames;
  final Set<String> knownRoleNames;
  final Map<String, String> customEmoji;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final body = switch (item.kind) {
      PaletteKind.channel => _channel(tokens),
      PaletteKind.person => PalettePersonBody(
        member: item.member!,
        label: item.label,
        query: query,
        reason: item.reason,
      ),
      PaletteKind.message => _message(tokens),
      PaletteKind.transcript => PaletteTranscriptBody(
        hit: item.transcript!,
        channelLabel: item.messageChannelLabel ?? 'a channel',
        query: query,
        lines: touch ? 2 : 1,
      ),
      PaletteKind.action => _action(tokens),
      PaletteKind.filter => PaletteFilterRowBody(item: item),
    };
    return PaletteRowShell(
      highlighted: highlighted,
      touch: touch,
      current: item.isCurrent,
      semanticLabel: item.semanticLabel ?? item.label,
      onTap: onTap,
      child: body,
    );
  }

  Widget _channel(AppTokens tokens) {
    final channel = item.channel!;
    final glyph = channel.isGroupDm
        ? Consumer(
            builder: (context, ref, _) => GroupAvatarStack(
              memberIds: [
                for (final id in channel.groupMemberIds)
                  if (id != ref.watch(sessionProvider).tokens?.userId) id,
              ],
            ),
          )
        : channel.kind != 'dm'
        ? ChannelKindIcon(
            glyph: ChannelGlyphKind.of(channel.kind),
            restricted: channel.restricted ?? false,
            color: tokens.textSecondary,
          )
        : Icon(
            AppIcons.account,
            size: AppSizes.icon16,
            color: tokens.textSecondary,
          );
    return Row(
      spacing: AppSpacing.s12,
      children: [
        glyph,
        Expanded(
          child: paletteHighlighted(
            item.label,
            query,
            AppText.ui.copyWith(color: tokens.textPrimary),
          ),
        ),
        if (item.isCurrent)
          Text(
            "You're here",
            style: AppText.caption.copyWith(color: tokens.accent),
          ),
        if (item.categoryName != null)
          // Capped rather than flexible, so it sits at the row's right edge.
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(
              item.categoryName!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.code.copyWith(
                fontSize: AppText.caption.fontSize,
                color: tokens.textSecondary,
              ),
            ),
          ),
      ],
    );
  }

  Widget _message(AppTokens tokens) {
    final message = item.message!;
    final terms = parseSearchQuery(query).text;
    final style = AppText.ui.copyWith(color: tokens.textPrimary);
    // A phone row has two lines to show the match on, as wide as a desktop row has one.
    final lines = touch ? 2 : 1;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: AppSpacing.s12,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(
            AppIcons.chat,
            size: AppSizes.icon16,
            color: tokens.textSecondary,
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // A file's name is not markdown, so a hit found only in a file marks it as plain text.
              message.content.isEmpty
                  ? paletteHighlightedWords(
                      item.label,
                      terms,
                      style,
                      maxLines: lines,
                    )
                  : PaletteMessageText(
                      text: item.label,
                      terms: terms,
                      maxLines: lines,
                      knownUsernames: knownUsernames,
                      knownRoleNames: knownRoleNames,
                      customEmoji: customEmoji,
                      copiedMentions: message.copiedMentions,
                    ),
              PaletteMessageMeta(
                message: message,
                channelLabel: item.messageChannelLabel ?? 'a channel',
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _action(AppTokens tokens) => Row(
    spacing: AppSpacing.s12,
    children: [
      if (item.leading != null)
        Icon(item.leading, size: AppSizes.icon16, color: tokens.textSecondary),
      Expanded(
        child: paletteHighlighted(
          item.label,
          query,
          AppText.ui.copyWith(color: tokens.textPrimary),
        ),
      ),
      if (item.hint != null)
        Text(
          item.hint!,
          style: AppText.caption.copyWith(color: tokens.textSecondary),
        ),
    ],
  );
}

/// A message hit's second line: author, channel and day.
class PaletteMessageMeta extends StatelessWidget {
  const PaletteMessageMeta({
    super.key,
    required this.message,
    required this.channelLabel,
  });

  final api.Message message;
  final String channelLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final style = AppText.code.copyWith(
      fontSize: AppText.caption.fontSize,
      color: tokens.textSecondary,
    );
    final day = formatMessageDay(message.createdAt);
    final file = matchedVoiceTranscript(message) != null
        ? 'a voice message'
        : matchedAttachmentName(message);
    return Row(
      children: [
        PaletteMessageAuthor(
          authorId: message.authorId,
          cachedDisplayName: message.authorDisplayName,
          posted: postedAsOf(message),
          style: style,
        ),
        Flexible(
          child: Text(
            ' in $channelLabel \u00B7 $day${file == null ? '' : ' \u00B7 in $file'}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
      ],
    );
  }
}

/// The Enter keycap on the highlighted row, drawn like [AppKbd].
class PaletteEnterKeycap extends StatelessWidget {
  const PaletteEnterKeycap({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Semantics(
      label: 'Enter',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
        decoration: BoxDecoration(
          border: Border.all(color: tokens.borderSubtle),
          borderRadius: BorderRadius.circular(AppRadii.control),
        ),
        child: Icon(
          AppIcons.enterKey,
          // Sized to the keycap text beside it, as AppKbd's label is.
          size: AppText.micro.fontSize,
          color: tokens.textSecondary,
        ),
      ),
    );
  }
}

/// The search field's trailing Esc keycap; tapping it closes the palette.
class PaletteEscKeycap extends StatelessWidget {
  const PaletteEscKeycap({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    key: const Key('palette-esc'),
    onTap: onTap,
    child: const MouseRegion(
      cursor: SystemMouseCursors.click,
      child: AppKbd('Esc'),
    ),
  );
}

/// The floating card's footer: the keys that move through results, and the
/// prefixes that narrow them. Desktop only, since a phone has no such keys.
class PaletteFooter extends StatelessWidget {
  const PaletteFooter({super.key, this.filtering = false});

  /// A message search names its own keys: Tab completes, Backspace takes a filter off.
  final bool filtering;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final hintStyle = AppText.caption.copyWith(color: tokens.textSecondary);
    Widget hint(List<String> keys, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.s4,
      children: [
        for (final key in keys) AppKbd(key),
        Text(label, style: hintStyle),
      ],
    );
    Widget prefixHint(String glyph, String label) => Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: glyph,
            style: AppText.code.copyWith(color: tokens.textPrimary),
          ),
          TextSpan(text: ' $label'),
        ],
      ),
      style: hintStyle,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 4),
      child: Row(
        children: [
          Expanded(
            child: Wrap(
              spacing: AppSpacing.s16,
              runSpacing: AppSpacing.s4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                hint(const ['↑', '↓'], 'Move'),
                hint(const ['Enter'], 'Open'),
                if (!filtering) hint(const ['Shift', 'Enter'], 'All results'),
                hint(const ['Tab'], filtering ? 'Complete' : 'Next section'),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.s12),
          if (filtering)
            hint(const ['Backspace'], 'Remove filter')
          else ...[
            prefixHint('#', 'channels'),
            const SizedBox(width: AppSpacing.s12),
            prefixHint('@', 'people'),
          ],
        ],
      ),
    );
  }
}
