// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rows of buttons and select menus a bot attaches to its message (docs/decisions/0039-bot-message-buttons.md).
/// Layout follows the width it is given: a row wraps rather than scrolling.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../providers/button_presses.dart';
import '../providers/invite_preview.dart' show openWrittenLink;
import '../../../widgets/link_destination.dart';
import '../../emoji/providers/emoji_catalog_provider.dart';
import '../../emoji/widgets/bot_emoji.dart';
import '../../emoji/widgets/custom_emoji_image.dart';
import 'message_inline.dart' show rewriteTimes;
import 'message_select.dart';

/// A failure stays a readable line under the row, not a full-width banner.
const double _errorMaxWidth = 480;

const double _hostMaxWidth = 220;

/// Room for one character; what a grid of numbers or a game board is made of.
const double _minWidth = 40;

/// Up to this width a button joins the shared width; a longer label keeps its own.
const double _sharedMaxWidth = 96;

/// A label that is nothing but the name of a custom emoji, how the server writes a button that only has one.
final _emojiLabel = RegExp(r'^:(\w+):$');

AppButtonVariant _variantFor(api.ComponentButtonStyle style) => switch (style) {
  // Soft, not filled: several may share a message and only one action per screen is filled.
  api.ComponentButtonStyle.primary => AppButtonVariant.soft,
  api.ComponentButtonStyle.secondary => AppButtonVariant.secondary,
  api.ComponentButtonStyle.success => AppButtonVariant.success,
  api.ComponentButtonStyle.danger => AppButtonVariant.danger,
  api.ComponentButtonStyle.link => AppButtonVariant.ghost,
};

/// What a button shows: its words, and the picture before them.
class _Face {
  const _Face({
    required this.label,
    required this.spoken,
    this.emojiId,
    this.gone,
  });

  /// [botNames] is what bots call their own emoji, by id; [unknownBots] what one without a
  /// picture is called, asked only where there is one.
  factory _Face.of(
    api.MessageButton button,
    Map<String, String> emoji, {
    Map<String, String> botNames = const {},
    String Function(String token)? unknownBots,
  }) {
    final label = rewriteTimes(button.label);
    final written = button.emoji ?? label;
    // A button's own emoji comes as the bare name.
    final name = _emojiLabel.firstMatch(written)?.group(1) ?? button.emoji;
    final id = name == null ? null : emoji[name.toLowerCase()];
    final gone = id == null && name != null && isBotEmojiToken(':$name:')
        ? ':$name:'
        : null;
    final hasPicture = id != null || gone != null;
    final words = button.emoji == null && hasPicture ? '' : label;
    return _Face(
      // Without its picture a button still has to show something.
      label: words.isEmpty && !hasPicture ? written : words,
      spoken: switch (words) {
        '' when gone != null => unknownBots?.call(gone) ?? 'emoji',
        '' => botNames[id] ?? name ?? written,
        _ => words,
      },
      emojiId: id,
      gone: gone,
    );
  }

  final String label;
  final String spoken;
  final String? emojiId;

  /// The `:name:` of a bot's emoji that is not there.
  final String? gone;

  bool get hasPicture => emojiId != null || gone != null;
}

/// The width the short buttons of several rows share, so that rows of
/// different lengths stand in columns. Null for a single row, which has
/// nothing to line up with.
double? _sharedWidth(
  BuildContext context,
  List<api.ComponentRow> rows,
  Map<String, String> emoji,
) {
  if (rows.where((r) => r.buttons.isNotEmpty).length < 2) return null;
  final limit = MediaQuery.textScalerOf(context).scale(_sharedMaxWidth);
  var widest = _minWidth;
  for (final button in rows.expand((r) => r.buttons)) {
    if (button.style == api.ComponentButtonStyle.link) continue;
    final face = _Face.of(button, emoji);
    final width = AppButton.widthOf(
      context,
      face.label,
      size: AppButtonSize.sm,
      variant: _variantFor(button.style),
      leading: face.hasPicture,
    );
    if (width <= limit) widest = math.max(widest, width);
  }
  // Rounded up, or the last pixel fraction would cut a label.
  return widest.ceilToDouble();
}

/// [unavailable] disables every button, for a message whose bot is gone.
class MessageButtons extends ConsumerWidget {
  const MessageButtons({
    super.key,
    required this.channelId,
    required this.messageId,
    required this.rows,
    this.customEmoji = const {},
    this.unavailable = false,
  });

  final String channelId;
  final String messageId;
  final List<api.ComponentRow> rows;

  /// Lower-cased emoji name to emoji id, as `MessageBody` takes it.
  final Map<String, String> customEmoji;
  final bool unavailable;

  bool _holds(String customId) => rows.any(
    (row) =>
        row.select?.customId == customId ||
        row.buttons.any((button) => button.customId == customId),
  );

  Widget _rowView(
    api.ComponentRow row,
    ({
      double? width,
      Map<String, String> emoji,
      Map<String, String> botNames,
      String Function(String token) unknownBots,
    })
    look,
    Map<String, ButtonPress> presses,
    void Function(String customId, [List<String>? values]) press,
  ) {
    if (row.select case final select?) {
      return MessageSelectView(
        messageId: messageId,
        select: select,
        pending: presses[select.customId]?.pending ?? false,
        disabled: unavailable || select.disabled,
        onChosen: (values) => press(select.customId, values),
      );
    }
    return Wrap(
      spacing: AppSpacing.s4,
      runSpacing: AppSpacing.s4,
      children: [
        for (final button in row.buttons)
          _ButtonView(
            button: button,
            face: _Face.of(
              button,
              look.emoji,
              botNames: look.botNames,
              unknownBots: look.unknownBots,
            ),
            sharedWidth: look.width,
            pending: presses[button.customId]?.pending ?? false,
            disabled: unavailable || button.disabled,
            onPressed: button.customId == null
                ? null
                : () => press(button.customId!),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (rows.isEmpty) return const SizedBox.shrink();
    return SystemFontsBuilder(builder: (context, _) => _rows(context, ref));
  }

  Widget _rows(BuildContext context, WidgetRef ref) {
    final look = (
      width: _sharedWidth(context, rows, customEmoji),
      emoji: customEmoji,
      botNames: customEmoji.isEmpty
          ? const <String, String>{}
          : ref.watch(botEmojiNamesProvider),
      unknownBots: (String token) => ref.watch(unlistedEmojiProvider(token)),
    );
    final presses = ref.watch(messageButtonPressesProvider(messageId));
    final controller = ref.read(buttonPressesProvider.notifier);
    void press(String customId, [List<String>? values]) => unawaited(
      controller.press(
        channelId: channelId,
        messageId: messageId,
        customId: customId,
        values: values,
      ),
    );
    // A layout has several of these, and only the pressed one says what failed.
    final failed = presses.values
        .where(
          (p) => p.status == ButtonPressStatus.failed && _holds(p.customId),
        )
        .firstOrNull;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: kMessageColumnMax),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final row in rows)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.s4),
              child: _rowView(row, look, presses, press),
            ),
          if (failed != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.s8),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _errorMaxWidth),
                child: AppErrorState(
                  message: failed.failure ?? 'That did not work.',
                  onRetry: () {
                    controller.dismiss(messageId, failed.customId);
                    press(failed.customId, failed.values);
                  },
                  onDismiss: () =>
                      controller.dismiss(messageId, failed.customId),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ButtonView extends ConsumerWidget {
  const _ButtonView({
    required this.button,
    required this.face,
    required this.sharedWidth,
    required this.pending,
    required this.disabled,
    required this.onPressed,
  });

  final api.MessageButton button;
  final _Face face;
  final double? sharedWidth;
  final bool pending;
  final bool disabled;
  final VoidCallback? onPressed;

  VoidCallback? _linkPressed(WidgetRef ref, String? url) {
    if (url == null) return null;
    return () => openWrittenLink(ref, url);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isLink = button.style == api.ComponentButtonStyle.link;
    final url = button.url;
    final _Face(:emojiId, :gone) = face;
    final view = ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: isLink ? 0 : sharedWidth ?? _minWidth,
      ),
      // A raised ground: on the tint of a message that names the reader most buttons would vanish.
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Theme.of(context).extension<AppTokens>()!.surfaceRaised,
          borderRadius: BorderRadius.circular(AppRadii.control),
        ),
        child: AppButton(
          label: face.label,
          semanticLabel: face.spoken,
          variant: _variantFor(button.style),
          size: AppButtonSize.sm,
          icon: isLink ? AppIcons.externalLink : null,
          leading: emojiId != null
              ? CustomEmojiImage(emojiId: emojiId, size: AppSizes.icon16)
              : gone != null
              ? BotEmoji(gone, size: AppSizes.icon16, named: false)
              : null,
          disabled: disabled,
          busy: pending && !isLink,
          onPressed: isLink ? _linkPressed(ref, url) : onPressed,
        ),
      ),
    );
    return isLink ? _WithHost(url: url, child: view) : view;
  }
}

/// Puts the destination host under a link button, so a label cannot pose as another site.
class _WithHost extends StatelessWidget {
  const _WithHost({required this.url, required this.child});

  final String? url;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final url = this.url;
    if (url == null || destinationHostOf(url) == null) return child;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        child,
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.s4),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _hostMaxWidth),
            child: LinkDestination(url: url),
          ),
        ),
      ],
    );
  }
}
