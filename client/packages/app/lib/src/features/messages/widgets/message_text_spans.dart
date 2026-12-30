// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';
import '../../channels/providers/channel_by_id_provider.dart';
import '../../../hidden_characters.dart';
import '../../../routing/routes.dart';
import '../../emoji/providers/emoji_catalog_provider.dart';
import '../../emoji/widgets/bot_emoji.dart';
import '../../emoji/widgets/custom_emoji_image.dart';
import '../../emoji/widgets/emoji_name_tip.dart';
import '../../emoji/widgets/emoji_names.dart';
import '../../members/providers/mention_names.dart';
import '../../members/widgets/member_profile.dart';
import '../../../widgets/link_destination.dart';
import '../../../widgets/copied_as.dart';
import '../../../widgets/text_link.dart';
import 'message_inline.dart';
import 'message_spoiler.dart';
import 'message_time.dart';
import 'message_time_text.dart';

/// Turning parsed inline nodes into the spans a `Text.rich` draws, plus the
/// mention chip one of them renders as.
///
/// Split from `message_text.dart` when the message-link node pushed that file
/// past its hard line ceiling, in the same `part of` shape
/// `message_store_channels.dart` already uses. The seam is widgets versus spans:
/// above is what owns state and lifecycle (the recognizers a tap needs, and
/// their disposal), here is the pure mapping from a node to a span, which has
/// none.

/// Whether [raw] (the whole `@name` token, `@` included) should render as a
/// chip: either it names someone in [knownUsernames], or it is one of the
/// two reserved words above. Rendering a reserved word as a chip says
/// nothing about whether the sender actually held `Perm.mentionEveryone` -
/// that permission only ever gates who gets woken for it, never whether the
/// word itself is recognised - so it is drawn the same way regardless.
bool _isRenderableMention(String raw, Set<String> knownUsernames) {
  final name = raw.substring(1).toLowerCase();
  return knownUsernames.contains(name) || _reservedMentions.contains(name);
}

/// Whether [name] (already brackets-stripped) should render as a role chip:
/// it names a role in [knownRoleNames]. Unlike [_isRenderableMention] there
/// is no reserved-word fallback - `@[everyone]` is a literal role name, not
/// the mass mention, and `roles_for_names` on the server refuses to resolve
/// it for exactly that reason; see its own doc comment.
bool _isRenderableRole(String name, Set<String> knownRoleNames) =>
    knownRoleNames.contains(name.toLowerCase());

/// Walks a [parseInline] tree into `InlineSpan`s. Bold, italic and
/// strikethrough are a style diff on a wrapping [TextSpan]; Flutter merges a
/// child span's style onto its parent's at paint time, which is the whole
/// mechanism nesting rides on: an [InlineBold] wrapping an [InlineItalic]
/// needs no combined style computed here, each node states only its own diff.
/// Everything [buildSpans] needs beyond the nodes themselves, bundled so the
/// recursion passes one value rather than six and so a link can reach both
/// its colour and the recognizer owner that will dispose it.
class InlineContext {
  const InlineContext({
    required this.knownUsernames,
    required this.knownRoleNames,
    required this.customEmoji,
    required this.ambientStyle,
    required this.linkColor,
    required this.makeLinkRecognizer,
    required this.makeMessageLinkRecognizer,
    this.makeEmojiNameSpan,
    this.leadsTo,
  });

  /// The same, for the words of a link to [url].
  InlineContext leadingTo(String url) => InlineContext(
    knownUsernames: knownUsernames,
    knownRoleNames: knownRoleNames,
    customEmoji: customEmoji,
    ambientStyle: ambientStyle,
    linkColor: linkColor,
    makeLinkRecognizer: makeLinkRecognizer,
    makeMessageLinkRecognizer: makeMessageLinkRecognizer,
    leadsTo: url,
  );

  final Set<String> knownUsernames;
  final Set<String> knownRoleNames;
  final Map<String, String> customEmoji;
  final TextStyle ambientStyle;
  final Color linkColor;

  /// Creates a tap recognizer for [url] and hands it to whoever owns the
  /// run's lifecycle, so it is disposed with the widget rather than leaked.
  final TapGestureRecognizer Function(String url) makeLinkRecognizer;

  /// The same, for a message link, which is followed inside the app rather than
  /// handed to the OS.
  final TapGestureRecognizer Function(String raw) makeMessageLinkRecognizer;

  /// Wraps a standard emoji in a span that can name it; null leaves emoji as
  /// plain text (a poll's one-line text, which owns no tip).
  final TextSpan Function(String glyph, String name)? makeEmojiNameSpan;

  /// Where a press on the text leads, inside a masked link.
  final String? leadsTo;
}

/// A `WidgetSpan` for a chip or image set in running text. The paragraph
/// already scales the placeholder by the text scale, so the child must not
/// read the ambient scaler again or it grows by the factor squared.
WidgetSpan inlineWidgetSpan(
  Widget child, {
  PlaceholderAlignment alignment = PlaceholderAlignment.middle,
  TextBaseline? baseline,
}) => WidgetSpan(
  alignment: alignment,
  baseline: baseline,
  child: MediaQuery.withNoTextScaling(child: child),
);

List<InlineSpan> buildSpans(List<InlineNode> nodes, InlineContext ctx) => [
  for (final node in nodes)
    switch (node) {
      InlineText(:final text) when ctx.leadsTo != null => _linkSpan(
        text,
        ctx,
        ctx.leadsTo!,
      ),
      InlineText(:final text) => _textWithEmojiNames(text, ctx),
      InlineCode(:final text) => inlineWidgetSpan(AppInlineCode(text)),
      InlineMention(:final raw) =>
        _isRenderableMention(raw, ctx.knownUsernames)
            ? inlineWidgetSpan(_UserMentionChip(raw))
            : TextSpan(text: raw),
      InlineRoleMention(:final name) =>
        _isRenderableRole(name, ctx.knownRoleNames)
            ? inlineWidgetSpan(_MentionChip('@$name'))
            : TextSpan(text: '@[$name]'),
      InlineChannelMention(:final channelId) => inlineWidgetSpan(
        ChannelMentionChip(channelId: channelId),
      ),
      InlineEmoji(:final raw) => _emojiSpan(raw, ctx),
      InlineTime() when ctx.leadsTo != null => _linkSpan(
        describeTime(node),
        ctx,
        ctx.leadsTo!,
      ),
      InlineTime() => inlineWidgetSpan(
        MessageTime(node, style: ctx.ambientStyle),
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
      ),
      InlineLink(:final url) => _linkSpan(url, ctx, url),
      InlineMaskedLink(:final children, :final url, isApart: true) => TextSpan(
        children: [
          ...buildSpans(children, ctx),
          const TextSpan(text: ' '),
          _linkSpan(url, ctx, url),
        ],
      ),
      InlineMaskedLink(:final children, :final url) => TextSpan(
        children: [
          ...buildSpans(children, ctx.leadingTo(url)),
          const TextSpan(text: ' '),
          inlineWidgetSpan(LinkDestination(url: url)),
        ],
      ),
      InlineMessageLink(:final raw) => TextSpan(
        text: 'message link',
        style: TextStyle(
          color: ctx.linkColor,
          decoration: TextDecoration.underline,
          decorationColor: ctx.linkColor,
        ),
        recognizer: ctx.makeMessageLinkRecognizer(raw),
        mouseCursor: SystemMouseCursors.click,
      ),
      InlineBold(:final children) => TextSpan(
        style: const TextStyle(fontWeight: AppWeights.semi),
        children: buildSpans(children, ctx),
      ),
      InlineItalic(:final children) => TextSpan(
        style: const TextStyle(fontStyle: FontStyle.italic),
        children: buildSpans(children, ctx),
      ),
      InlineStrikethrough(:final children) => TextSpan(
        style: const TextStyle(decoration: TextDecoration.lineThrough),
        children: buildSpans(children, ctx),
      ),
      InlineSpoiler(:final children) => inlineWidgetSpan(
        MessageSpoiler(
          style: ctx.ambientStyle,
          spans: buildSpans(children, ctx),
        ),
      ),
    },
];

/// [text] as a link to [url].
TextSpan _linkSpan(String text, InlineContext ctx, String url) => TextSpan(
  text: text,
  style: TextStyle(
    color: ctx.linkColor,
    decoration: TextDecoration.underline,
    decorationColor: ctx.linkColor,
  ),
  recognizer: ctx.makeLinkRecognizer(url),
  mouseCursor: SystemMouseCursors.click,
);

/// The chip for `@username`, reading the member's name in this space when one
/// is known and naming the username on hover so equal names stay tellable.
/// A press opens the member's profile, as a press on an author's name does.
class _UserMentionChip extends ConsumerWidget {
  const _UserMentionChip(this.raw);

  final String raw;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = raw.substring(1).toLowerCase();
    final shown = ref.watch(mentionNamesProvider.select((names) => names[key]));
    final profile = ref.watch(mentionProfileProvider(key));
    final chip = shown == null
        ? _MentionChip(raw)
        : Tooltip(
            message: raw,
            waitDuration: emojiNameHoverRest,
            // Read as the name on screen; a separate "@username" node would be read before the message.
            excludeFromSemantics: true,
            child: _MentionChip('@$shown'),
          );
    if (profile == null) return chip;
    return Semantics(
      button: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => unawaited(showMemberProfile(context, profile: profile)),
          // Still selectable so a copy keeps the mention, but pointing reads as a press.
          child: DefaultSelectionStyle.merge(
            mouseCursor: SystemMouseCursors.click,
            child: chip,
          ),
        ),
      ),
    );
  }
}

/// Smaller in text smaller than a message's, such as an embed's fields.
double _emojiSizeIn(TextStyle style) {
  final body = AppText.body.fontSize!;
  final size = style.fontSize ?? body;
  return size < body ? _emojiSize * size / body : _emojiSize;
}

InlineSpan _emojiSpan(String raw, InlineContext ctx) {
  final id = customEmojiIdFor(raw, ctx.customEmoji);
  final leadsTo = ctx.leadsTo;
  final size = _emojiSizeIn(ctx.ambientStyle);
  if (id == null && isBotEmojiToken(raw)) {
    return _pictureSpan(raw, BotEmoji(raw, size: size), ctx);
  }
  if (id == null) {
    return leadsTo == null ? TextSpan(text: raw) : _linkSpan(raw, ctx, leadsTo);
  }
  final image = Consumer(
    builder: (context, ref, child) {
      final own = ref.watch(botEmojiNamesProvider.select((m) => m[id]));
      return Tooltip(
        message: own == null ? raw : ':$own:',
        waitDuration: emojiNameHoverRest,
        excludeFromSemantics: true,
        child: child,
      );
    },
    child: CustomEmojiImage(emojiId: id, label: raw, size: size),
  );
  return _pictureSpan(raw, image, ctx);
}

/// An emoji's picture, which a selection copies as [raw].
InlineSpan _pictureSpan(String raw, Widget image, InlineContext ctx) {
  final leadsTo = ctx.leadsTo;
  final shown = leadsTo == null
      ? image
      : TextLink(onOpen: ctx.makeLinkRecognizer(leadsTo).onTap!, child: image);
  return inlineWidgetSpan(CopiedAs(raw, child: shown));
}

/// The first codepoint a catalog emoji can start with; below it is plain text
/// (Latin, punctuation, the odd trademark sign), which never gets a tip.
const int _emojiFloor = 0x2190;

/// [text] with each standard emoji in its own span from
/// [InlineContext.makeEmojiNameSpan], the rest left as runs of plain text.
InlineSpan _textWithEmojiNames(String text, InlineContext ctx) {
  final make = ctx.makeEmojiNameSpan;
  if (make == null || !text.runes.any((r) => r >= _emojiFloor)) {
    return TextSpan(text: text);
  }
  final spans = <InlineSpan>[];
  final plain = StringBuffer();
  for (final glyph in text.characters) {
    final name = glyph.runes.first >= _emojiFloor
        ? standardEmojiShortcode(glyph)
        : null;
    if (name == null) {
      plain.write(glyph);
      continue;
    }
    if (plain.isNotEmpty) {
      spans.add(TextSpan(text: plain.toString()));
      plain.clear();
    }
    spans.add(make(glyph, name));
  }
  if (plain.isNotEmpty) spans.add(TextSpan(text: plain.toString()));
  return spans.length == 1 ? spans.single : TextSpan(children: spans);
}

/// A pill's own padding is layout width: at 4dp a side it read as a second space
/// on each side of the mention, so it stays under half a space.
const double _mentionPillInset = 2;

/// `--accent-text` on `--accent-soft`, matching the design's mention pill.
/// Not a design-system component: a mention is a message-body decoration
/// specific to this screen, not a control other surfaces reuse.
class _MentionChip extends StatelessWidget {
  const _MentionChip(this.text);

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

/// Inline-only spans for a single line of text that is not a message body
/// (a poll's question or option, a search hit): no block markdown, links stay
/// inert, drawn as [drawableText]. [recognizers] collects what was created so
/// the caller can dispose it.
List<InlineSpan> inlineTextSpans(
  String text, {
  required Map<String, String> customEmoji,
  required TextStyle ambientStyle,
  required Color linkColor,
  required List<TapGestureRecognizer> recognizers,
  Set<String> knownUsernames = const {},
  Set<String> knownRoleNames = const {},
}) {
  TapGestureRecognizer inert(String _) {
    final recognizer = TapGestureRecognizer();
    recognizers.add(recognizer);
    return recognizer;
  }

  return buildSpans(
    parseInline(drawableText(text)),
    InlineContext(
      knownUsernames: knownUsernames,
      knownRoleNames: knownRoleNames,
      customEmoji: customEmoji,
      ambientStyle: ambientStyle,
      linkColor: linkColor,
      makeLinkRecognizer: inert,
      makeMessageLinkRecognizer: inert,
    ),
  );
}

/// One line tall: [AppText.body] is 15px at a 1.45 line height, so an inline
/// emoji is that product rather than a pixel value chosen to look right.
/// [CustomEmojiImage] defaults to the picker's 20; running text is not the
/// picker, so it says what it needs.
final double _emojiSize = AppText.body.fontSize! * AppText.body.height!;

/// The two reserved mentions `crates/slimm-server/src/push/recipients.rs`
/// resolves specially, never a real account (`validate_username` in
/// `http/auth.rs` refuses to register either, case-insensitively) - kept
/// lower-case, matched the same way against a lower-cased [raw].
const _reservedMentions = {'everyone', 'here'};
