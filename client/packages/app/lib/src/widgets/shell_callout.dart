// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// News above the signed-in shell with one thing to do about it and a way to
/// put it away: beside the words where they fit on one line, else under them.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

/// Below this the message and its answers stop fitting on one line.
const double _inlineWidth = 640;

class ShellCallout extends StatelessWidget {
  const ShellCallout({
    super.key,
    required this.message,
    required this.actionLabel,
    required this.onAction,
    required this.onDismiss,
    this.tone = AppCalloutTone.accent,
    this.icon,
  });

  final String message;
  final String actionLabel;
  final VoidCallback onAction;
  final VoidCallback onDismiss;
  final AppCalloutTone tone;

  /// Null for the one of [tone].
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final words = Text(message, style: TextStyle(color: tokens.textPrimary));
    final actions = Wrap(
      spacing: AppSpacing.s8,
      children: [
        AppButton(
          label: actionLabel,
          size: AppButtonSize.sm,
          onPressed: onAction,
        ),
        AppButton(
          label: 'Dismiss',
          size: AppButtonSize.sm,
          onPressed: onDismiss,
        ),
      ],
    );
    return Semantics(
      liveRegion: true,
      child: LayoutBuilder(
        builder: (context, box) {
          final inline = box.maxWidth >= _inlineWidth;
          return AppCallout(
            tone: tone,
            icon: icon,
            centred: inline,
            child: Flex(
              direction: inline ? Axis.horizontal : Axis.vertical,
              mainAxisSize: inline ? MainAxisSize.max : MainAxisSize.min,
              crossAxisAlignment: inline
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.start,
              spacing: inline ? AppSpacing.s12 : AppSpacing.s8,
              children: [
                if (inline) Expanded(child: words) else words,
                actions,
              ],
            ),
          );
        },
      ),
    );
  }
}
