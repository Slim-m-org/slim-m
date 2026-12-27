// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What every theme tile is made of: the frame, ringed and ticked while in
/// use, and the button around it, its menu on right click, long press and the
/// menu key.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'theme_menu_region.dart';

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

/// The button every tile is: name, state, focus ring, tap and menu.
class ThemeTileButton extends StatefulWidget {
  const ThemeTileButton({
    super.key,
    required this.label,
    required this.preview,
    required this.onUse,
    required this.builder,
    this.worn,
    this.enabled = true,
    this.focusNode,
    this.menuItems,
    this.menuHeader,
    this.radius = AppRadii.card,
  });

  /// What a screen reader says for the whole tile.
  final String label;
  final Widget preview;

  /// Null for a theme that cannot be used.
  final VoidCallback? onUse;

  /// Lays out the framed preview; [active] while the pointer or focus is on it.
  final Widget Function(BuildContext context, Widget frame, bool active)
  builder;

  /// Whether it is in use; null for a tile that is not a choice.
  final bool? worn;

  /// False while an action runs: the tile keeps focus but does nothing.
  final bool enabled;
  final FocusNode? focusNode;
  final List<Widget> Function(BuildContext, VoidCallback)? menuItems;
  final WidgetBuilder? menuHeader;
  final double radius;

  @override
  State<ThemeTileButton> createState() => _ThemeTileButtonState();
}

class _ThemeTileButtonState extends State<ThemeTileButton> {
  bool _hovered = false;
  bool _focused = false;

  bool get _usable => widget.enabled && widget.onUse != null;

  void _use() {
    if (_usable) widget.onUse!();
  }

  @override
  Widget build(BuildContext context) {
    final worn = widget.worn ?? false;
    final large = widget.radius == AppRadii.card;
    final frame = Stack(
      clipBehavior: Clip.none,
      children: [
        ThemeFrame(
          ringed: worn,
          focused: _focused,
          radius: widget.radius,
          child: widget.preview,
        ),
        if (worn)
          Positioned(
            right: large ? AppSpacing.s8 : AppSpacing.s4,
            top: large ? AppSpacing.s8 : AppSpacing.s4,
            child: ExcludeSemantics(
              child: ThemeTick(size: large ? AppSizes.icon24 : AppSizes.icon20),
            ),
          ),
      ],
    );
    return ThemeMenuRegion(
      items: widget.menuItems,
      enabled: widget.enabled,
      sheetHeader: widget.menuHeader,
      child: Semantics(
        container: true,
        button: true,
        enabled: _usable,
        selected: widget.worn,
        label: widget.label,
        child: FocusableActionDetector(
          focusNode: widget.focusNode,
          mouseCursor: _usable ? SystemMouseCursors.click : MouseCursor.defer,
          onShowHoverHighlight: (v) => setState(() => _hovered = v),
          onShowFocusHighlight: (v) => setState(() => _focused = v),
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) => _use(),
            ),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onUse == null ? null : _use,
            child: widget.builder(context, frame, _hovered || _focused),
          ),
        ),
      ),
    );
  }
}
