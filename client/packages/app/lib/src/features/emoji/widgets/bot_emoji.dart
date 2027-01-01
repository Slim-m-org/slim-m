// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An emoji of a bot or of another server, found by the name the server made for
/// it. That name tells nobody anything, so without a picture a neutral sign
/// stands there.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/emoji_catalog_provider.dart';
import '../providers/emoji_keys.dart';
import 'custom_emoji_image.dart';
import 'emoji_name_tip.dart' show emojiNameHoverRest;

export '../providers/emoji_keys.dart' show isBotEmojiToken;

class BotEmoji extends ConsumerWidget {
  const BotEmoji(
    this.token, {
    super.key,
    required this.size,
    this.named = true,
  });

  /// The `:name:` in the text; see [isBotEmojiToken].
  final String token;
  final double size;

  /// False where an enclosing control already says it.
  final bool named;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = customEmojiIdFor(token, ref.watch(customEmojiIndexProvider));
    if (id != null) {
      return CustomEmojiImage(
        emojiId: id,
        size: size,
        label: named ? token : null,
      );
    }
    final isListHere = ref.watch(unknownBotEmojiProvider) == removedEmojiWords;
    final words = ref.watch(unlistedEmojiProvider(token));
    final sign = isListHere
        ? CustomEmojiImage(emojiId: emojiNameOf(token), size: size)
        : SizedBox.square(dimension: size);
    if (!named) return sign;
    return Tooltip(
      message: words == removedEmojiWords ? words : '',
      waitDuration: emojiNameHoverRest,
      excludeFromSemantics: true,
      child: Semantics(label: words, image: true, child: sign),
    );
  }
}
