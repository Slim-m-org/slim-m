// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a suggestion shows before its name: the emoji, the member's avatar,
/// or a glyph for the kind of thing it is. Shared by the list and the strip
/// so the same offer looks the same in both.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../channels/widgets/channel_kind_icon.dart';
import '../../emoji/widgets/custom_emoji_image.dart';
import '../../members/widgets/user_avatar.dart';
import '../../modules/widgets/entry_kind_style.dart';
import 'composer_autocomplete_items.dart';

class AutocompleteLeading extends StatelessWidget {
  const AutocompleteLeading(this.suggestion, {super.key});

  final AutocompleteSuggestion suggestion;

  /// The slot every leading mark is centered in, so names line up.
  static const double slot = 20;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: slot,
    child: Center(child: _mark(context)),
  );

  Widget _mark(BuildContext context) {
    final suggestion = this.suggestion;
    if (suggestion.imageEmoji != null) {
      return CustomEmojiImage(
        emojiId: suggestion.imageEmoji!.id,
        label: suggestion.imageEmoji!.shortcode,
        size: AppSizes.icon16,
      );
    }
    if (suggestion.channel case final channel?) {
      return ChannelKindIcon(
        glyph: ChannelGlyphKind.of(channel.kind),
        restricted: channel.restricted,
        color: Theme.of(context).extension<AppTokens>()!.textSecondary,
      );
    }
    if (suggestion.userId != null) {
      return UserAvatar(
        userId: suggestion.userId!,
        name: suggestion.userName ?? suggestion.label,
        size: AppAvatarSize.s16,
      );
    }
    if (suggestion.glyph != null) {
      return Text(
        suggestion.glyph!,
        // Matches the icon fallback below's own size, so the leading slot reads level.
        style: const TextStyle(fontSize: AppSizes.icon16, height: 1.1),
      );
    }
    final IconData icon;
    if (suggestion.isMassMention) {
      icon = AppIcons.members;
    } else if (suggestion.isRoleMention) {
      icon = AppIcons.shield;
    } else {
      icon = suggestion.entryKind?.icon ?? AppIcons.code;
    }
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Icon(icon, size: AppSizes.icon16, color: tokens.textSecondary);
  }
}

/// A suggestion's height, at the density of whatever input is in use.
double autocompleteRowHeight(BuildContext context) =>
    AppTouchTargets.of(context) ? AppSizes.rowTouch : AppSizes.controlMd;

/// What a screen reader says for [suggestion], the same in the list and the strip.
String autocompleteSemanticLabel(AutocompleteSuggestion suggestion) => [
  suggestion.label,
  if (suggestion.channel case final channel?)
    '${channel.restricted ? 'private ' : ''}'
        '${ChannelGlyphKind.of(channel.kind).name} channel',
  if (suggestion.entryKind case final kind?)
    if (!(suggestion.detail ?? '').contains(kind.label)) kind.label,
  ?suggestion.detail,
  if (suggestion.offline) 'bot offline',
].join(', ');
