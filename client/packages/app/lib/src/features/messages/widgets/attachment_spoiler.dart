// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An attachment its sender marked as a spoiler: drawn blurred and inert
/// under a "Spoiler" pill until the viewer chooses to look. The text spoiler
/// (`message_spoiler.dart`) is the same idea for words.
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

const double _minWidth = 160;
const double _minHeight = 96;

class AttachmentSpoilerCover extends StatefulWidget {
  const AttachmentSpoilerCover({
    super.key,
    required this.filename,
    required this.onReveal,
    this.shown = false,
    required this.child,
  });

  final String filename;
  final VoidCallback onReveal;

  /// The viewer looked: [child] is drawn as it is. The keyboard focus stays on this place, so
  /// that Tab goes into what appeared and a key held too long presses none of it.
  final bool shown;

  /// The attachment as it would render, blurred. Neither the mouse, the
  /// keyboard nor a selection reaches into it.
  final Widget child;

  @override
  State<AttachmentSpoilerCover> createState() => _AttachmentSpoilerCoverState();
}

class _AttachmentSpoilerCoverState extends State<AttachmentSpoilerCover> {
  final _place = FocusNode(debugLabel: 'spoiler');
  bool _focused = false;

  @override
  void dispose() {
    _place.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.shown) {
      return Focus(
        focusNode: _place,
        skipTraversal: true,
        includeSemantics: false,
        child: widget.child,
      );
    }
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final onReveal = widget.onReveal;
    return Semantics(
      button: true,
      label: 'Spoiler, ${widget.filename}. Activate to show it.',
      onTap: onReveal,
      excludeSemantics: true,
      child: FocusableActionDetector(
        focusNode: _place,
        mouseCursor: SystemMouseCursors.click,
        onShowFocusHighlight: (shown) => setState(() => _focused = shown),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              onReveal();
              return null;
            },
          ),
        },
        child: GestureDetector(
          onTap: () {
            AppHaptics.selection();
            onReveal();
          },
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadii.control),
            child: Stack(
              children: [
                // Room for the pill even before the image has loaded, or behind a tiny one.
                const SizedBox(width: _minWidth, height: _minHeight),
                IgnorePointer(
                  child: ExcludeFocus(
                    child: SelectionContainer.disabled(
                      child: ImageFiltered(
                        imageFilter: ui.ImageFilter.blur(
                          sigmaX: 28,
                          sigmaY: 28,
                        ),
                        child: widget.child,
                      ),
                    ),
                  ),
                ),
                Positioned.fill(
                  child: ColoredBox(
                    color: tokens.surfaceBase.withValues(alpha: 0.35),
                  ),
                ),
                Positioned.fill(
                  // Large text on a small gallery tile would not fit otherwise.
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: SelectionContainer.disabled(
                      child: _SpoilerPill(tokens: tokens),
                    ),
                  ),
                ),
                if (_focused)
                  Positioned.fill(
                    child: DecoratedBox(
                      key: const Key('spoiler-focus-ring'),
                      decoration: BoxDecoration(
                        border: Border.all(
                          color: tokens.focusRing,
                          width: focusRingWidth,
                        ),
                        borderRadius: BorderRadius.circular(AppRadii.control),
                      ),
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

class _SpoilerPill extends StatelessWidget {
  const _SpoilerPill({required this.tokens});

  final AppTokens tokens;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.s12,
      vertical: AppSpacing.s4,
    ),
    decoration: BoxDecoration(
      color: tokens.surfaceRaised,
      border: Border.all(color: tokens.borderStrong),
      borderRadius: BorderRadius.circular(AppRadii.full),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          AppIcons.spoiler,
          size: AppSizes.icon16,
          color: tokens.textPrimary,
        ),
        const SizedBox(width: AppSpacing.s4),
        Text(
          'Spoiler',
          style: AppText.ui.copyWith(
            color: tokens.textPrimary,
            fontWeight: AppWeights.semi,
          ),
        ),
      ],
    ),
  );
}
