// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one-line channel topic in a header, readable in full on demand.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

/// Hover shows the whole topic in a tooltip; a tap opens it in `showAppSheet`
/// (desktop-vs-mobile rule 3: a sheet on touch, a dialog from 600 wide).
class ChannelTopicText extends StatelessWidget {
  const ChannelTopicText({super.key, required this.topic, this.dense = false});

  final String topic;

  /// Takes only the text's own height, for a bar too short to hold a 44 dp row; the touch reach comes from [AppTouchHitArea].
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final touch = AppTouchTargets.of(context);
    // Left-aligned so the hit area is the text's own width, not the space after it.
    return Align(
      alignment: Alignment.centerLeft,
      child: AppTouchHitArea(
        child: dense
            ? _denseTap(context, tokens)
            : FocusableTapTarget(
                semanticLabel: topic,
                // Hiding all of the content would strand the tooltip's screen-reader node; the text alone is hidden below.
                labelSaysAll: false,
                ringRadius: AppRadii.control,
                onTap: () => _showFullTopic(context),
                builder: (context, focused, hovered) {
                  final text = ExcludeSemantics(
                    child: Text(
                      topic,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.caption.copyWith(
                        color: tokens.textSecondary,
                      ),
                    ),
                  );
                  return touch
                      ? text
                      : Tooltip(
                          message: topic,
                          // The tap target is already named by the topic.
                          excludeFromSemantics: true,
                          child: text,
                        );
                },
              ),
      ),
    );
  }

  Widget _denseTap(BuildContext context, AppTokens tokens) => Semantics(
    button: true,
    label: topic,
    excludeSemantics: true,
    onTap: () => _showFullTopic(context),
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _showFullTopic(context),
      child: Text(
        topic,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppText.caption.copyWith(color: tokens.textSecondary),
      ),
    ),
  );

  void _showFullTopic(BuildContext context) =>
      showChannelTopicSheet(context, topic);
}

Future<void> showChannelTopicSheet(BuildContext context, String topic) =>
    showAppSheet<void>(
      context,
      builder: (context) {
        final tokens = Theme.of(context).extension<AppTokens>()!;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const AppSheetHeader('Channel topic'),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.s16,
                0,
                AppSpacing.s16,
                AppSpacing.s16,
              ),
              child: SelectableText(
                topic,
                style: AppText.body.copyWith(color: tokens.textPrimary),
              ),
            ),
          ],
        );
      },
    );
