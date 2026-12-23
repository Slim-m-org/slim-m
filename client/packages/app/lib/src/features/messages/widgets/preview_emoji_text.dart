// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A one-line preview of a message with the deployment's own emoji drawn as
/// images, the way the transcript draws them, instead of as the `:shortcode:`
/// that was typed.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../message_preview.dart';
import '../../emoji/providers/emoji_catalog_provider.dart';
import '../../emoji/widgets/bot_emoji.dart';
import '../../emoji/widgets/custom_emoji_image.dart';
import 'message_text_spans.dart' show inlineWidgetSpan;

final _shortcode = RegExp(r':[A-Za-z0-9_]{1,32}:');

/// One line of [style], which is how tall an emoji set in it is drawn.
double previewEmojiSize(TextStyle style) =>
    (style.fontSize ?? AppText.ui.fontSize!) *
    (style.height ?? AppText.ui.height!);

/// [preview] as spans, with each `:shortcode:` that [source]'s parse reads as
/// one of [customEmoji] drawn [size] square.
///
/// [preview] is the flattened line cut from [source], so a token the cut
/// split in two stays the text it was.
List<InlineSpan> previewEmojiSpans(
  String preview, {
  required String source,
  required Map<String, String> customEmoji,
  required double size,
}) {
  if (!preview.contains(':')) {
    return [TextSpan(text: preview)];
  }
  final tokens = previewEmojiTokens(source);
  if (tokens.isEmpty) return [TextSpan(text: preview)];
  final spans = <InlineSpan>[];
  var textFrom = 0;
  var at = preview.indexOf(':');
  while (at >= 0) {
    final raw = _shortcode.matchAsPrefix(preview, at)?.group(0);
    final isEmoji = raw != null && tokens.contains(raw);
    final id = isEmoji ? customEmojiIdFor(raw, customEmoji) : null;
    if (id == null && !(isEmoji && isBotEmojiToken(raw))) {
      at = preview.indexOf(':', at + 1);
      continue;
    }
    if (at > textFrom) {
      spans.add(TextSpan(text: preview.substring(textFrom, at)));
    }
    spans.add(
      inlineWidgetSpan(
        id == null
            ? BotEmoji(raw!, size: size)
            : CustomEmojiImage(emojiId: id, label: raw, size: size),
      ),
    );
    textFrom = at + raw!.length;
    at = preview.indexOf(':', textFrom);
  }
  if (textFrom < preview.length) {
    spans.add(TextSpan(text: preview.substring(textFrom)));
  }
  return spans;
}

class PreviewEmojiText extends ConsumerWidget {
  const PreviewEmojiText(
    this.preview, {
    super.key,
    required this.source,
    this.style,
    this.maxLines = 1,
  });

  /// The flattened line to draw.
  final String preview;

  /// The message content [preview] was cut from.
  final String source;
  final TextStyle? style;
  final int maxLines;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final effective = DefaultTextStyle.of(context).style.merge(style);
    return Text.rich(
      TextSpan(
        children: previewEmojiSpans(
          preview,
          source: source,
          customEmoji: ref.watch(customEmojiIndexProvider),
          size: previewEmojiSize(effective),
        ),
      ),
      style: style,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
    );
  }
}
