// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Puts the news of a copy above the signed-in shell: it is done, or it waits.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';
import '../../../widgets/banner_host_layout.dart';
import '../providers/move_server_news.dart';

class MoveServerNewsHost extends ConsumerWidget {
  const MoveServerNewsHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final news = ref.watch(moveServerNewsProvider);
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return BannerHostLayout(
      banner: news == null
          ? null
          : Material(
              color: tokens.surfaceBase,
              child: SafeArea(bottom: false, child: _NewsBanner(news)),
            ),
      child: child,
    );
  }
}

class _NewsBanner extends StatelessWidget {
  const _NewsBanner(this.news);

  final MoveServerNews news;

  void _saw(BuildContext context) => unawaited(
    sawMoveServerNews(
      ProviderScope.containerOf(context, listen: false),
      news.key,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final message = Text(
      news.words,
      style: TextStyle(color: tokens.textPrimary),
    );
    final actions = Wrap(
      spacing: AppSpacing.s8,
      children: [
        AppButton(
          label: news.isGood ? 'Next steps' : 'See why',
          size: AppButtonSize.sm,
          onPressed: () {
            _saw(context);
            unawaited(context.push(Routes.adminMoveServer));
          },
        ),
        AppButton(
          label: 'Dismiss',
          size: AppButtonSize.sm,
          onPressed: () => _saw(context),
        ),
      ],
    );
    return Semantics(
      liveRegion: true,
      child: LayoutBuilder(
        builder: (context, box) {
          final inline = box.maxWidth >= _inlineWidth;
          return AppCallout(
            tone: news.isGood ? AppCalloutTone.accent : AppCalloutTone.warn,
            icon: news.isGood ? AppIcons.allPassed : null,
            centred: inline,
            child: Flex(
              direction: inline ? Axis.horizontal : Axis.vertical,
              mainAxisSize: inline ? MainAxisSize.max : MainAxisSize.min,
              crossAxisAlignment: inline
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.start,
              spacing: inline ? AppSpacing.s12 : AppSpacing.s8,
              children: [
                if (inline) Expanded(child: message) else message,
                actions,
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Below this the message and its answers stop fitting on one line.
const double _inlineWidth = 640;
