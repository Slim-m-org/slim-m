// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One thin line above the channels while a copy goes on, for the owner alone.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';
import '../../../routing/space_panes.dart';
import '../providers/move_server_line.dart';

const _barHeight = 2.0;

class MoveServerLine extends ConsumerWidget {
  const MoveServerLine({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final line = ref.watch(copyLineProvider);
    if (line == null) return const SizedBox.shrink();
    final tokens = Theme.of(context).extension<AppTokens>()!;
    void open() => unawaited(
      context.push(
        Routes.spaceSettingsPane(
          SpacePane.importExport,
          page: SpaceSubPage.import,
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s12,
        0,
        AppSpacing.s12,
        AppSpacing.s8,
      ),
      child: Semantics(
        button: true,
        label: '${line.words}. Open the copy',
        excludeSemantics: true,
        onTap: open,
        child: Material(
          color: tokens.accentSoft,
          borderRadius: BorderRadius.circular(AppRadii.card),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: const Key('copy-line'),
            onTap: open,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: AppTouchTargets.of(context)
                    ? AppSizes.rowTouch
                    : AppSizes.rowPointer,
              ),
              child: Stack(
                alignment: Alignment.centerLeft,
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      AppSpacing.s12,
                      AppSpacing.s8,
                      AppTouchTargets.of(context)
                          ? AppSpacing.s12
                          : AppSpacing.s4,
                      AppSpacing.s8,
                    ),
                    child: _Words(line),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: _barHeight,
                    child: FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: line.share,
                      child: ColoredBox(
                        color: line.isPaused || line.needsOwner
                            ? tokens.textSecondary
                            : tokens.accent,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Words extends StatelessWidget {
  const _Words(this.line);

  final CopyLine line;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      spacing: AppSpacing.s8,
      children: [
        Icon(
          line.needsOwner
              ? AppIcons.warning
              : line.isPaused
              ? AppIcons.pause
              : AppIcons.copy,
          size: AppSizes.icon16,
          color: line.needsOwner
              ? tokens.warnText
              : line.isPaused
              ? tokens.textSecondary
              : tokens.accent,
        ),
        Expanded(
          child: Text(
            line.words,
            style: AppText.ui.copyWith(color: tokens.textPrimary),
          ),
        ),
        // A docked rail has no room for it beside the words.
        if (AppTouchTargets.of(context))
          Icon(
            AppIcons.chevronRight,
            size: AppSizes.icon16,
            color: tokens.textSecondary,
          ),
      ],
    );
  }
}
