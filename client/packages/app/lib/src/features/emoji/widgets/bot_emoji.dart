// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot's own emoji, found by the name the server made for it. That name tells
/// nobody anything, so without a picture a neutral sign stands there.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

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
    final words = ref.watch(unknownBotEmojiProvider);
    final isRemoved = words == removedEmojiWords;
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final sign = SizedBox.square(
      dimension: size,
      child: isRemoved
          ? Icon(AppIcons.imageMissing, size: size, color: tokens.textSecondary)
          : null,
    );
    if (!named) return sign;
    return Tooltip(
      message: isRemoved ? words : '',
      waitDuration: emojiNameHoverRest,
      excludeFromSemantics: true,
      child: Semantics(label: words, image: true, child: sign),
    );
  }
}
