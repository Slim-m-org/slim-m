// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Play" under an app's surface when its module carries a web app
/// (decision 0149), with how many are in it. Draws nothing for any other app,
/// so an older server or a module without a page shows the scene alone.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';
import '../providers/web_apps.dart';

/// How long after the page closes the server has dropped the player.
const _seatDropsWithin = Duration(seconds: 2);

class WebAppPlayButton extends ConsumerWidget {
  const WebAppPlayButton({
    super.key,
    required this.channelId,
    required this.moduleId,
  });

  final String channelId;
  final String moduleId;

  Future<void> _play(BuildContext context) async {
    final container = ProviderScope.containerOf(context, listen: false);
    await context.push<void>(Routes.webApp(channelId, moduleId));
    // The server drops a seat when the socket goes, a beat after the page closed.
    container.invalidate(webAppsProvider(channelId));
    await Future<void>.delayed(_seatDropsWithin);
    container.invalidate(webAppsProvider(channelId));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final apps = ref.watch(webAppsProvider(channelId)).valueOrNull;
    final app = apps == null ? null : webAppOf(apps, moduleId);
    if (app == null) return const SizedBox.shrink();
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppButton(
            label: 'Play',
            icon: AppIcons.play,
            variant: AppButtonVariant.primary,
            semanticLabel: 'Play ${app.title}',
            onPressed: () => unawaited(_play(context)),
          ),
          const SizedBox(width: AppSpacing.s8),
          Text(
            webAppPlayingWords(app.playing),
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
        ],
      ),
    );
  }
}
