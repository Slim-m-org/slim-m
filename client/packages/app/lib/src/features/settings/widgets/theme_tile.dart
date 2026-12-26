// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one way a theme is offered: its preview, its name and who made it,
/// ringed and ticked while in use; the plain swatch a built-in shows instead.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/theme_look.dart';
import 'theme_preview.dart';

const _ringGap = 3.0;

/// A preview in its frame: a hairline, and outside it a ring while in use.
class ThemeFrame extends StatelessWidget {
  const ThemeFrame({
    super.key,
    required this.ringed,
    required this.child,
    this.focused = false,
    this.radius = AppRadii.card,
  });

  final bool ringed;
  final bool focused;
  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        ClipRRect(borderRadius: BorderRadius.circular(radius), child: child),
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: tokens.borderSubtle),
                borderRadius: BorderRadius.circular(radius),
              ),
            ),
          ),
        ),
        if (ringed || focused)
          Positioned(
            left: -_ringGap,
            top: -_ringGap,
            right: -_ringGap,
            bottom: -_ringGap,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(
                    color: focused ? tokens.focusRing : tokens.accentFill,
                    width: 2,
                  ),
                  borderRadius: BorderRadius.circular(radius + _ringGap),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// The tick on the theme in use.
class ThemeTick extends StatelessWidget {
  const ThemeTick({super.key, this.size = AppSizes.icon24});

  final double size;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: tokens.accentFill,
        shape: BoxShape.circle,
        border: Border.all(color: tokens.surfaceBase, width: 2),
      ),
      child: Icon(AppIcons.check, size: size * 0.58, color: tokens.accentOn),
    );
  }
}

/// A theme in the grid.
class ThemeTile extends StatelessWidget {
  const ThemeTile({
    super.key,
    required this.look,
    required this.inUse,
    required this.onTap,
    this.trailing,
  });

  final ThemeLook look;
  final bool inUse;
  final VoidCallback onTap;

  /// The menu's button, beside the name.
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final author = look.author;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.s8,
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              ThemeFrame(
                ringed: inUse,
                child: ThemePreview(look: look),
              ),
              if (look.isSpaceDefault || inUse)
                Positioned(
                  right: AppSpacing.s8,
                  top: AppSpacing.s8,
                  child: Row(
                    spacing: AppSpacing.s4,
                    children: [
                      if (look.isSpaceDefault) const _DefaultMark(),
                      if (inUse) const ThemeTick(),
                    ],
                  ),
                ),
            ],
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      look.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.ui.copyWith(
                        color: tokens.textPrimary,
                        fontWeight: AppWeights.medium,
                      ),
                    ),
                    if (author != null)
                      Text(
                        author,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.caption.copyWith(
                          color: tokens.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
        ],
      ),
    );
  }
}

/// Marks the theme a new member starts with.
class _DefaultMark extends StatelessWidget {
  const _DefaultMark();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s8,
        vertical: AppSpacing.s4,
      ),
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        borderRadius: BorderRadius.circular(AppRadii.full),
      ),
      child: Text(
        'Space default',
        style: AppText.micro.copyWith(
          color: tokens.textPrimary,
          fontWeight: AppWeights.medium,
        ),
      ),
    );
  }
}

/// A small preview with its name, for the quick row.
class ThemeQuickTile extends StatelessWidget {
  const ThemeQuickTile({
    super.key,
    required this.look,
    required this.inUse,
    required this.onTap,
  });

  final ThemeLook look;
  final bool inUse;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => _Small(
    name: look.name,
    inUse: inUse,
    onTap: onTap,
    child: ThemePreview(look: look),
  );
}

/// A built-in: its two surfaces and its accent, nothing more.
class ThemeSwatch extends StatelessWidget {
  const ThemeSwatch({
    super.key,
    required this.look,
    required this.inUse,
    required this.onTap,
  });

  final ThemeLook look;
  final bool inUse;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = look.tokens;
    return _Small(
      name: look.name,
      inUse: inUse,
      onTap: onTap,
      child: SizedBox(
        height: 44,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(flex: 3, child: ColoredBox(color: t.surfaceSunken)),
            Expanded(
              flex: 7,
              child: ColoredBox(
                color: t.surfaceBase,
                child: Center(
                  child: Container(
                    width: AppSizes.icon16,
                    height: AppSizes.icon16,
                    decoration: BoxDecoration(
                      color: t.accentFill,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Small extends StatelessWidget {
  const _Small({
    required this.name,
    required this.inUse,
    required this.onTap,
    required this.child,
  });

  final String name;
  final bool inUse;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.s8,
        children: [
          ThemeFrame(
            ringed: inUse,
            radius: AppRadii.control,
            child: SizedBox(width: double.infinity, child: child),
          ),
          Text(
            name,
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: AppText.caption.copyWith(
              color: inUse ? tokens.textPrimary : tokens.textSecondary,
              fontWeight: inUse ? AppWeights.medium : null,
            ),
          ),
        ],
      ),
    );
  }
}
