// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Asks a new owner what the Space is for; the answer only picks what its settings start with.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../space_starting_values.dart';
import '../../first_run/widgets/first_run_frame.dart';
import '../providers/admin_setup_controller.dart';

class SpacePurposePage extends ConsumerStatefulWidget {
  const SpacePurposePage({super.key, required this.step, required this.steps});

  final int step;
  final int steps;

  @override
  ConsumerState<SpacePurposePage> createState() => _SpacePurposePageState();
}

class _SpacePurposePageState extends ConsumerState<SpacePurposePage> {
  SpacePurpose? _chosen;
  bool _busy = false;
  bool _missing = false;
  String? _failure;

  Future<void> _save() async {
    final chosen = _chosen;
    if (_busy) return;
    if (chosen == null) {
      setState(() => _missing = true);
      return;
    }
    setState(() {
      _busy = true;
      _failure = null;
    });
    String? failure;
    try {
      await ref
          .read(adminSetupControllerProvider.notifier)
          .choosePurpose(chosen);
    } on api.ApiException catch (e, stack) {
      failure = reportFailureSentence(api.LogTag.ui, 'save this', e, stack);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _failure = failure;
    });
  }

  void _choose(SpacePurpose purpose) => setState(() {
    _chosen = purpose;
    _missing = false;
  });

  @override
  Widget build(BuildContext context) => FirstRunFrame(
    step: widget.step,
    stepCount: widget.steps,
    title: 'What is this Space for?',
    subtitle:
        'This sets a few things to start with. You can change them later.',
    skipLabel: 'Skip',
    busy: _busy,
    onContinue: () => unawaited(_save()),
    onSkip: () => unawaited(
      ref.read(adminSetupControllerProvider.notifier).skipPurpose(),
    ),
    error: _failure,
    onRetry: () => unawaited(_save()),
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppSpacing.s12,
      children: [
        _PurposeCard(
          icon: AppIcons.playing,
          title: 'Friends',
          detail: 'Calls have a soundboard.',
          selected: _chosen == SpacePurpose.friends,
          onTap: () => _choose(SpacePurpose.friends),
        ),
        _PurposeCard(
          icon: AppIcons.work,
          title: 'Work',
          detail: 'No soundboard in calls.',
          selected: _chosen == SpacePurpose.work,
          onTap: () => _choose(SpacePurpose.work),
        ),
        if (_missing)
          Semantics(
            liveRegion: true,
            child: Text(
              'Choose one, or skip this.',
              style: AppText.caption.copyWith(
                color: Theme.of(context).extension<AppTokens>()!.dangerText,
              ),
            ),
          ),
      ],
    ),
  );
}

/// Lets the focus ring's reserve hang over the sides, so a card's edge lines up with the title above it.
class _RingOutside extends StatelessWidget {
  const _RingOutside({required this.child});

  static const _reserve = focusRingGap + focusRingWidth;

  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final width = box.maxWidth + 2 * _reserve;
      return OverflowBox(
        fit: OverflowBoxFit.deferToChild,
        minWidth: width,
        maxWidth: width,
        child: child,
      );
    },
  );
}

class _PurposeCard extends StatelessWidget {
  const _PurposeCard({
    required this.icon,
    required this.title,
    required this.detail,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String detail;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return _RingOutside(
      child: FocusableTapTarget(
        onTap: onTap,
        selected: selected,
        semanticLabel: '$title. $detail',
        ringRadius: AppRadii.card,
        builder: (context, _, hovered) => AnimatedContainer(
          duration: AppMotion.reduced(context, AppMotion.base),
          padding: const EdgeInsets.all(AppSpacing.s16),
          decoration: BoxDecoration(
            color: selected ? tokens.accentSoft : null,
            borderRadius: BorderRadius.circular(AppRadii.card),
            border: Border.all(
              color: selected
                  ? tokens.accent
                  : hovered
                  ? tokens.borderStrong
                  : tokens.borderSubtle,
            ),
          ),
          // The label above already says both lines.
          child: ExcludeSemantics(
            child: Row(
              spacing: AppSpacing.s16,
              children: [
                Icon(
                  icon,
                  size: AppSizes.icon24,
                  color: selected ? tokens.accent : tokens.textSecondary,
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    spacing: 2,
                    children: [
                      Text(
                        title,
                        style: AppText.ui.copyWith(
                          color: tokens.textPrimary,
                          fontWeight: AppWeights.semi,
                        ),
                      ),
                      Text(
                        detail,
                        style: AppText.caption.copyWith(
                          color: tokens.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                // Keeps its room, so choosing never moves the words.
                Opacity(
                  opacity: selected ? 1 : 0,
                  child: Icon(
                    AppIcons.check,
                    size: AppSizes.icon16,
                    color: tokens.accent,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
