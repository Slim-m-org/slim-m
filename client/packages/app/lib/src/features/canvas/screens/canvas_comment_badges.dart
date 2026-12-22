// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A comment count on each commented object's top-right corner, which opens its thread.
/// Draws nothing on a server without comments and takes pointer only on the badges themselves.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../providers/canvas_comments.dart';

class CanvasCommentBadges extends ConsumerWidget {
  const CanvasCommentBadges({
    super.key,
    required this.channelId,
    required this.document,
    required this.onOpen,
  });

  final String channelId;
  final CanvasDocument document;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(canvasCommentsEnabledProvider)) {
      return const SizedBox.shrink();
    }
    final counts = ref.watch(canvasCommentCountsProvider(channelId));
    if (counts.isEmpty) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: document,
      builder: (context, _) {
        final camera = document.camera;
        return Stack(
          children: [
            for (final MapEntry(key: id, value: comments) in counts.entries)
              if (document.objectBounds(id) case final b?)
                Positioned(
                  left: (b.x + b.w - camera.x) * camera.zoom - AppSpacing.s4,
                  top: (b.y - camera.y) * camera.zoom + AppSpacing.s4,
                  child: FractionalTranslation(
                    translation: const Offset(-1, 0),
                    child: _Badge(
                      key: ValueKey('canvas-comment-badge-$id'),
                      comments: comments,
                      onTap: () => onOpen(id),
                    ),
                  ),
                ),
          ],
        );
      },
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({super.key, required this.comments, required this.onTap});

  final CanvasObjectComments comments;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final quiet = comments.resolved && !comments.mentionsMe;
    final tint = comments.mentionsMe ? tokens.accent : tokens.textSecondary;
    final label =
        '${comments.count} comment${comments.count == 1 ? '' : 's'}'
        '${comments.resolved ? ', resolved' : ''}'
        '${comments.mentionsMe ? ', mentions you' : ''}';
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AppTouchHitArea(
          child: Opacity(
            opacity: quiet ? 0.6 : 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: comments.mentionsMe
                    ? tokens.accentSoft
                    : tokens.surfaceRaised,
                borderRadius: BorderRadius.circular(AppRadii.control),
                border: Border.all(
                  color: comments.mentionsMe
                      ? tokens.accent
                      : tokens.borderSubtle,
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.s4,
                  vertical: AppSpacing.s4,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      comments.resolved ? AppIcons.check : AppIcons.chat,
                      size: AppSizes.icon16,
                      color: tint,
                    ),
                    const SizedBox(width: AppSpacing.s4),
                    Text(
                      '${comments.count}',
                      style: AppText.caption.copyWith(color: tint),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
