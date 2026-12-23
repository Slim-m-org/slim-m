// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rows of buttons and select menus a bot attaches to its message (docs/decisions/0039-bot-message-buttons.md).
/// Layout follows the width it is given: a row wraps rather than scrolling.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../external_link.dart';
import '../providers/button_presses.dart';
import '../../../widgets/link_destination.dart';
import 'message_select.dart';

/// A failure stays a readable line under the row, not a full-width banner.
const double _errorMaxWidth = 480;

const double _hostMaxWidth = 220;

/// Buttons of one character are a grid in most games, so they are all as wide.
const double _buttonMinWidth = 40;

AppButtonVariant _variantFor(api.ComponentButtonStyle style) => switch (style) {
  // Soft, not filled: several may share a message and only one action per screen is filled.
  api.ComponentButtonStyle.primary => AppButtonVariant.soft,
  api.ComponentButtonStyle.secondary => AppButtonVariant.secondary,
  api.ComponentButtonStyle.danger => AppButtonVariant.danger,
  api.ComponentButtonStyle.link => AppButtonVariant.ghost,
};

/// [unavailable] disables every button, for a message whose bot is gone.
class MessageButtons extends ConsumerWidget {
  const MessageButtons({
    super.key,
    required this.channelId,
    required this.messageId,
    required this.rows,
    this.unavailable = false,
  });

  final String channelId;
  final String messageId;
  final List<api.ComponentRow> rows;
  final bool unavailable;

  Widget _rowView(
    api.ComponentRow row,
    Map<String, ButtonPress> presses,
    void Function(String customId, [List<String>? values]) press,
  ) {
    if (row.select case final select?) {
      return MessageSelectView(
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
    final failed = presses.values
        .where((p) => p.status == ButtonPressStatus.failed)
        .firstOrNull;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: kMessageColumnMax),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final row in rows)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.s4),
              child: _rowView(row, presses, press),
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

class _ButtonView extends StatelessWidget {
  const _ButtonView({
    required this.button,
    required this.pending,
    required this.disabled,
    required this.onPressed,
  });

  final api.MessageButton button;
  final bool pending;
  final bool disabled;
  final VoidCallback? onPressed;

  VoidCallback? _linkPressed(String? url) {
    if (url == null) return null;
    return () => unawaited(openExternalHttpUrl(url));
  }

  @override
  Widget build(BuildContext context) {
    final isLink = button.style == api.ComponentButtonStyle.link;
    final url = button.url;
    Widget build({required bool busy}) => ConstrainedBox(
      constraints: const BoxConstraints(minWidth: _buttonMinWidth),
      child: AppButton(
        label: button.label,
        variant: _variantFor(button.style),
        size: AppButtonSize.sm,
        icon: isLink ? AppIcons.externalLink : null,
        disabled: disabled,
        busy: busy,
        onPressed: isLink ? _linkPressed(url) : onPressed,
      ),
    );
    if (isLink) return _WithHost(url: url, child: build(busy: false));
    if (!pending) return build(busy: false);
    // The invisible copy holds the label's width so the spinner swaps in without a reflow.
    return Stack(
      children: [
        Visibility(
          visible: false,
          maintainSize: true,
          maintainState: true,
          maintainAnimation: true,
          child: build(busy: false),
        ),
        Positioned.fill(child: build(busy: true)),
      ],
    );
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
