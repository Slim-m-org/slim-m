// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The compact in-chat card of an app whose module carries a web app
/// (decision 0149): a thumbnail, the title, one status line with how many are
/// in it, and Join (or Play when the room is empty). Draws nothing for any
/// other app, so a module without a page keeps the scene alone.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';
import '../providers/web_apps.dart';
import 'web_app_thumb.dart';

/// The widest the card grows on a desktop row; on a phone it is the row.
const webAppCardMaxWidth = 360.0;

/// Identifies the card's box for geometry checks.
const webAppCardKey = Key('web-app-card');

class WebAppCard extends ConsumerWidget {
  const WebAppCard({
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
    await Future<void>.delayed(webAppSeatSettles);
    container.invalidate(webAppsProvider(channelId));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final apps = ref.watch(webAppsProvider(channelId)).valueOrNull;
    final app = apps == null ? null : webAppOf(apps, moduleId);
    if (app == null) return const SizedBox.shrink();
    return WebAppCardBody(app: app, onPlay: () => unawaited(_play(context)));
  }
}

/// The card itself, given the app's live entry; [onPlay] runs for Join and Play.
class WebAppCardBody extends StatelessWidget {
  const WebAppCardBody({super.key, required this.app, required this.onPlay});

  final api.WebApp app;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final live = app.playing > 0;
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: webAppCardMaxWidth),
        child: Container(
          key: webAppCardKey,
          padding: const EdgeInsets.all(AppSpacing.s8),
          decoration: BoxDecoration(
            color: tokens.surfaceSunken,
            border: Border.all(color: tokens.borderSubtle),
            borderRadius: BorderRadius.circular(AppRadii.card),
          ),
          child: Row(
            children: [
              const WebAppThumb(),
              const SizedBox(width: AppSpacing.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      app.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.ui.copyWith(color: tokens.textPrimary),
                    ),
                    Text(
                      webAppPlayingWords(app.playing),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.caption.copyWith(
                        color: live ? tokens.accent : tokens.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.s8),
              AppButton(
                label: live ? 'Join' : 'Play',
                icon: AppIcons.play,
                variant: live
                    ? AppButtonVariant.primary
                    : AppButtonVariant.secondary,
                size: AppButtonSize.sm,
                semanticLabel: '${live ? 'Join' : 'Play'} ${app.title}',
                onPressed: onPlay,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
