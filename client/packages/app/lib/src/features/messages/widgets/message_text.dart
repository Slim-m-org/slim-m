// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Rendering a message body: fenced code, headings, quotes, lists, inline
/// markdown, mentions, and the deployment's own `:shortcode:` emoji.
///
/// Inline nesting (`**bold with *italic* inside**`) comes from
/// `message_inline.dart`'s recursive-descent parser; this file walks its tree
/// into `InlineSpan`s and is where the leaf tokens that need data (mention,
/// role mention, emoji) get resolved against what this message actually has.
///
/// There is no mention *highlighting* protocol on the wire; deciding whether
/// an `@name` token becomes a chip is a client-side judgement, applied to an
/// `@name` that matches a real, currently-known member's username, or to the
/// two reserved words `@everyone`/`@here` (`push::recipients` in
/// `crates/slimm-server`, gated there on `Perm.mentionEveryone` - rendering a
/// chip here does not imply the sender actually held it, only that the word
/// is one the server recognises). An `@` that matches neither renders as
/// plain text, so nothing here invents a person who is not real. An
/// `@[Role Name]` token follows the identical rule against a currently-known
/// role name instead - see [_isRenderableRole].
///
/// A `:shortcode:` resolves the same way and for the same reason: only a name
/// the deployment actually holds becomes an image, and everything else stays
/// the text that was typed.
library;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../hidden_characters.dart';
import '../../../message_link.dart';
import '../../../providers/providers.dart';
import '../../../providers/toasts.dart';
import '../../channels/widgets/channel_rail.dart' show selectedChannelId;
import '../../emoji/widgets/emoji_name_tip.dart';
import '../../members/providers/user_profiles.dart' show isGoneProvider;
import 'message_jump.dart' show jumpToMessage;
import 'copied_mentions.dart';
import '../providers/copied_message.dart';
import 'message_code_block_runner.dart';
import 'message_fences.dart';
import 'message_inline.dart';
import 'message_markdown_blocks.dart';
import 'message_parse_cache.dart';
import 'message_text_spans.dart';
import '../providers/author_is_bot.dart';
import '../providers/invite_preview.dart' show openWrittenLink;

export 'mention_chips.dart' show ChannelMentionChip;
export 'message_text_spans.dart' show inlineTextSpans;

/// A message body: fenced code blocks rendered through [AppCodeBlock], and
/// everything else split into headings, quotes, lists and paragraphs, each
/// carrying its own nested inline markdown. [knownUsernames] should be
/// lower-cased; pass an empty set while the member list has not loaded rather
/// than guessing.
class MessageBody extends StatelessWidget {
  const MessageBody({
    super.key,
    required this.content,
    required this.knownUsernames,
    this.messageId,
    this.knownRoleNames = const {},
    this.customEmoji = const {},
    this.dim = false,
    this.announceSending = false,
    this.trailing,
    this.runnable = true,
    this.style = AppText.body,
    this.maskedLinks = false,
    this.copiedMentions = const [],
  });

  final String content;

  /// Whom [content] means where it names people, for one copied from elsewhere.
  final List<api.CopiedMention> copiedMentions;

  /// Size and weight of running text; a heading keeps its own.
  final TextStyle style;

  /// Whether `[words](address)` is a link: only in what a bot or webhook wrote
  /// or what was copied from elsewhere, see [writesMaskedLinksProvider].
  final bool maskedLinks;

  /// False where the body is only shown, so a fenced block offers no Run.
  final bool runnable;

  /// A short note set after the last word of the body, as part of the same
  /// line of text (the edited marker). A body that does not end in running
  /// text (a code block last) shows it on a line of its own instead.
  final Widget? trailing;

  /// The message these blocks belong to, so a fenced code block's Run result
  /// is shared against `(messageId, block index)` and seen by everyone. Null
  /// where there is no stable message to key against (a forwarded body,
  /// tests), which leaves a run ephemeral and per-viewer, as it was before.
  final String? messageId;
  final Set<String> knownUsernames;

  /// Lower-cased role name to render an `@[Role Name]` token as a chip.
  /// Defaulted to empty (every caller that has not been given a member
  /// roster to derive it from) rather than required, so a role mention
  /// simply renders as plain text until one is supplied - the same fallback
  /// [knownUsernames] would want but cannot have, since that one is already
  /// load-bearing for every existing caller and test.
  final Set<String> knownRoleNames;

  /// Lower-cased emoji name to emoji id, from `customEmojiIndexProvider`.
  /// Defaulted rather than required so a caller with no emoji to resolve
  /// (and every existing test) renders shortcodes as the plain text they are.
  final Map<String, String> customEmoji;

  /// True for a pending or failed send, which reads as provisional rather
  /// than delivered.
  final bool dim;

  /// True only while still sending: dims the same way [dim] does, and also
  /// gives the body a "Sending" semantics label, since [dim] on its own is a
  /// sighted-only cue - a screen reader reading this body's text got nothing
  /// distinguishing it from an already-delivered message. Deliberately not
  /// merged with [dim] itself: a caller dimming for some other reason
  /// (there is none today) must not also announce a delivery state that
  /// is not true.
  final bool announceSending;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;

    // Provisional-to-delivered ink lerps rather than snapping on confirm.
    final body = TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: dim ? 1.0 : 0.0),
      duration: AppMotion.reduced(context, AppMotion.base),
      curve: AppMotion.entrance,
      builder: (context, t, _) {
        final baseColor = Color.lerp(
          tokens.textPrimary,
          tokens.textSecondary,
          t,
        )!;

        final widgets = _blockWidgets((
          text: baseColor,
          quiet: tokens.textSecondary,
        ));

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < widgets.length; i++) ...[
              if (i > 0) const SizedBox(height: AppSpacing.s4),
              widgets[i],
            ],
          ],
        );
      },
    );

    // Its own container node: this body's several blocks already carry their own semantics, so a non-container label would have nowhere unambiguous to merge into.
    return announceSending
        ? Semantics(container: true, label: 'Sending', child: body)
        : body;
  }

  List<Widget> _blockWidgets(_Inks inks) {
    final blocks = cachedMessageBlocks(withPeople(content, copiedMentions));
    final widgets = <Widget>[];
    // Counts only fenced blocks, so a block's index (the shared-run key) is stable regardless of the text around it.
    var codeBlockIndex = 0;
    var trailed = false;
    for (final block in blocks) {
      switch (block) {
        case TextBlock():
          final texts = _textWidgets(block, inks, blocks.last);
          trailed = trailed || texts.carriesTrailing;
          widgets.addAll(texts.widgets);
        case CodeBlock(:final language, :final code):
          widgets.add(
            MessageCodeBlockRunner(
              language: language,
              code: code,
              messageId: messageId,
              blockIndex: codeBlockIndex++,
              runnable: runnable,
            ),
          );
      }
    }
    if (trailing != null && !trailed) {
      widgets.add(Padding(padding: _trailingLineInset, child: trailing));
    }
    return widgets;
  }

  ({List<Widget> widgets, bool carriesTrailing}) _textWidgets(
    TextBlock block,
    _Inks inks,
    MessageBlock lastBlock,
  ) {
    final mds = cachedMarkdownBlocks(block.text);
    final endsMessage = identical(block, lastBlock);
    final names = (
      users: knownUsernames,
      roles: knownRoleNames,
      emoji: customEmoji,
      maskedLinks: maskedLinks,
    );
    return (
      widgets: [
        for (final md in mds)
          _buildMarkdownBlock(
            md,
            names: names,
            inks: inks,
            style: style,
            trailing: endsMessage && identical(md, mds.last) ? trailing : null,
          ),
      ],
      carriesTrailing: endsMessage && mds.isNotEmpty && trailing != null,
    );
  }
}

/// One line of a bot's own card, such as the name of a field: inline markdown
/// as in a [MessageBody], but no headings or lists.
class MessageLine extends StatelessWidget {
  const MessageLine(
    this.text, {
    super.key,
    required this.knownUsernames,
    required this.knownRoleNames,
    required this.customEmoji,
    required this.style,
    required this.color,
  });

  final String text;
  final Set<String> knownUsernames;
  final Set<String> knownRoleNames;
  final Map<String, String> customEmoji;
  final TextStyle style;
  final Color color;

  @override
  Widget build(BuildContext context) => _MessageTextRun(
    text: drawableText(text),
    knownUsernames: knownUsernames,
    knownRoleNames: knownRoleNames,
    customEmoji: customEmoji,
    maskedLinks: true,
    color: color,
    baseStyle: style,
  );
}

/// A sub-grid optical gap above a trailing note that has to sit on its own line.
const _trailingLineInset = EdgeInsets.only(top: 2);

/// Running text, and the small text under it.
typedef _Inks = ({Color text, Color quiet});

/// What a run of text looks its names up in, and whether it may mask a link.
typedef _Names = ({
  Set<String> users,
  Set<String> roles,
  Map<String, String> emoji,
  bool maskedLinks,
});

/// Picks the type step and rendering shell for one [MarkdownBlock], then
/// hands its text to [_MessageTextRun] for inline parsing. Only headings
/// change the type style, from the scale's own three largest steps, never an
/// invented size.
Widget _buildMarkdownBlock(
  MarkdownBlock block, {
  required _Names names,
  required _Inks inks,
  required TextStyle style,
  Widget? trailing,
}) {
  Widget run(String text, TextStyle style, {Color? color, Widget? trailing}) =>
      _MessageTextRun(
        text: text,
        knownUsernames: names.users,
        knownRoleNames: names.roles,
        customEmoji: names.emoji,
        maskedLinks: names.maskedLinks,
        color: color ?? inks.text,
        baseStyle: style,
        trailing: trailing,
      );
  switch (block) {
    // Only a note's splitter yields a fence; a message's own fences were taken out before this.
    case ParagraphBlock(:final text) || FenceBlock(:final text):
      return run(text, style, trailing: trailing);
    case SmallTextBlock(:final text):
      return run(text, AppText.caption, color: inks.quiet, trailing: trailing);
    case HeadingBlock(:final level, :final text):
      final headingStyle = switch (level) {
        1 => AppText.title,
        2 => AppText.heading,
        _ => AppText.body,
      }.copyWith(fontWeight: AppWeights.semi);
      return run(text, headingStyle, trailing: trailing);
    case QuoteBlock(:final text, :final blocks):
      return MarkdownQuote(
        child: blocks == null
            ? run(text, style, trailing: trailing)
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < blocks.length; i++) ...[
                    if (i > 0) const SizedBox(height: AppSpacing.s4),
                    _buildMarkdownBlock(
                      blocks[i],
                      names: names,
                      inks: inks,
                      style: style,
                      trailing: i == blocks.length - 1 ? trailing : null,
                    ),
                  ],
                ],
              ),
      );
    case ListBlock(:final items):
      return MarkdownList(
        items: items,
        style: style,
        children: [
          for (final item in items)
            run(
              item.text,
              style,
              trailing: identical(item, items.last) ? trailing : null,
            ),
        ],
      );
  }
}

/// One run of text with inline markdown, mentions and custom emoji picked
/// out. [baseStyle] carries size and weight; [color] is applied on top of it
/// so dimmed (pending/failed) messages still work at any heading level.
class _MessageTextRun extends ConsumerStatefulWidget {
  const _MessageTextRun({
    required this.text,
    required this.knownUsernames,
    required this.knownRoleNames,
    required this.customEmoji,
    required this.color,
    this.maskedLinks = false,
    this.baseStyle = AppText.body,
    this.trailing,
  });

  final Widget? trailing;
  final bool maskedLinks;
  final String text;
  final Set<String> knownUsernames;
  final Set<String> knownRoleNames;
  final Map<String, String> customEmoji;
  final Color color;
  final TextStyle baseStyle;

  @override
  ConsumerState<_MessageTextRun> createState() => _MessageTextRunState();
}

class _MessageTextRunState extends ConsumerState<_MessageTextRun> {
  /// Link tap recognizers built for the current spans. A `TextSpan`'s
  /// recognizer is not disposed for you, so they are owned here, rebuilt on
  /// each build and released in [dispose] - a link inside a message row that
  /// scrolls off would otherwise leak one per rebuild.
  final List<GestureRecognizer> _recognizers = [];
  final _nameTip = EmojiNameTipController();

  @override
  void dispose() {
    _nameTip.dispose();
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  TapGestureRecognizer _makeLinkRecognizer(String url) {
    final recognizer = TapGestureRecognizer()..onTap = _opening(url);
    _recognizers.add(recognizer);
    return recognizer;
  }

  /// A link to a copied Discord message leads to the copy. Looked up while
  /// drawing, so that a press that does leave the app still counts as one.
  VoidCallback _opening(String url) {
    final number = discordMessageNumber(url);
    final copy = number == null
        ? null
        : ref.watch(copiedMessageProvider(number)).valueOrNull;
    if (copy == null) return () => openWrittenLink(ref, url);
    return () => jumpToMessage(
      GoRouter.of(context),
      ref.read,
      currentChannelId: selectedChannelId(context),
      channelId: copy.channelId,
      messageId: copy.messageId,
      threadParentChannelId: copy.threadParentChannelId,
    );
  }

  TapGestureRecognizer _makeMessageLinkRecognizer(String raw) {
    final recognizer = TapGestureRecognizer()..onTap = () => _openMessage(raw);
    _recognizers.add(recognizer);
    return recognizer;
  }

  /// A standard emoji's run of text, which names itself on hover (pointer
  /// platforms) or on a long press of the glyph itself (touch, where a long
  /// press anywhere else on the row still opens the message menu).
  TextSpan _makeEmojiNameSpan(String glyph, String name) {
    final touch =
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    if (!touch) {
      return TextSpan(
        text: glyph,
        onEnter: (event) =>
            _nameTip.showAfterRest(context, name, event.position),
        onExit: (_) => _nameTip.hide(),
      );
    }
    final recognizer = LongPressGestureRecognizer()
      ..onLongPressStart = (details) {
        _nameTip.show(context, name, details.globalPosition);
      }
      ..onLongPressEnd = (_) {
        _nameTip.hideAfter(emojiNameLinger);
      }
      ..onLongPressCancel = _nameTip.hide;
    _recognizers.add(recognizer);
    return TextSpan(text: glyph, recognizer: recognizer);
  }

  /// Follows a message link inside the app. Never reaches [launchUrl]: see
  /// [InlineMessageLink] for why that separation is the point.
  ///
  /// A link to another deployment is refused rather than followed, which is the
  /// same call `deep_links.dart` makes about an invite arriving while signed in:
  /// one deployment is one community in v1, so following it would be a server
  /// switch, and that is a product decision a tapped link has no standing to
  /// make.
  void _openMessage(String raw) {
    final link = parseMessageLink(raw);
    if (link == null) return;
    if (!messageLinkIsHere(link, ref.read(serverUrlProvider))) {
      // A server switch is not a tapped link's call; see _openMessage's doc.
      ref
          .read(toastsProvider.notifier)
          .show('That link is for a different server.');
      return;
    }
    jumpToMessage(
      GoRouter.of(context),
      ref.read,
      currentChannelId: selectedChannelId(context),
      channelId: link.channelId,
      messageId: link.messageId,
    );
  }

  @override
  Widget build(BuildContext context) {
    _disposeRecognizers();
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final style = widget.baseStyle.copyWith(color: widget.color);
    return Text.rich(
      TextSpan(
        style: style,
        children: [
          ...buildSpans(
            cachedInline(widget.text, maskedLinks: widget.maskedLinks),
            InlineContext(
              knownUsernames: widget.knownUsernames,
              knownRoleNames: widget.knownRoleNames,
              customEmoji: widget.customEmoji,
              ambientStyle: style,
              linkColor: tokens.accent,
              makeLinkRecognizer: _makeLinkRecognizer,
              makeMessageLinkRecognizer: _makeMessageLinkRecognizer,
              makeEmojiNameSpan: _makeEmojiNameSpan,
              isGone: (userId) => ref.watch(isGoneProvider(userId)),
            ),
          ),
          if (widget.trailing case final trailing?)
            inlineWidgetSpan(
              Padding(
                padding: const EdgeInsets.only(left: AppSpacing.s4),
                child: trailing,
              ),
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
            ),
        ],
      ),
    );
  }
}
