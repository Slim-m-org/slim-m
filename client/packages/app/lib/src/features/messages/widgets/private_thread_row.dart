// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A private thread in the threads sheet of the channel it belongs to.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';
import '../../channels/providers/channel_notification_overrides_controller.dart';
import '../../channels/widgets/channel_kind_icon.dart';
import '../../settings/providers/display_density.dart';
import '../providers/unread_indicator_rules.dart';

/// It has a name and a transcript of its own, so it opens as a channel does
/// rather than beside a message.
class PrivateThreadRow extends ConsumerWidget {
  const PrivateThreadRow({
    super.key,
    required this.thread,
    required this.router,
  });

  final Channel thread;
  final GoRouter router;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final density = ref.watch(messageDensityControllerProvider);
    final indicator = unreadIndicatorForChannel(
      thread,
      channelOverride: ref.watch(
        channelNotificationOverridesProvider.select(
          (s) => s.effectiveFor(thread),
        ),
      ),
      isDm: false,
    );
    final isNew = indicator.unread || indicator.mentioned;
    return ListTile(
      dense: density == AppDensity.compact,
      visualDensity: density.tileVisualDensity,
      onTap: () {
        Navigator.of(context).pop();
        router.go(Routes.channel(thread.id));
      },
      leading: SizedBox.square(
        dimension: density.listAvatarSize,
        child: Center(
          child: ExcludeSemantics(
            child: ChannelKindIcon(
              glyph: ChannelGlyphKind.text,
              restricted: true,
              color: tokens.textSecondary,
            ),
          ),
        ),
      ),
      title: Text(
        thread.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        semanticsLabel: isNew ? '${thread.name}, unread' : null,
        style: TextStyle(
          fontWeight: isNew ? AppWeights.medium : AppWeights.regular,
        ),
      ),
      subtitle: const Text('Private thread'),
      trailing: isNew
          ? AppListRow.indicatorDot(
              mentioned: indicator.mentioned,
              color: indicator.mentioned
                  ? tokens.accentFill
                  : tokens.textPrimary,
            )
          : null,
    );
  }
}
