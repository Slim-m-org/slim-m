// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The profile card's actions, drawn as labelled tiles, as square icon
/// buttons, or as the rows of one menu.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/anchored_menu.dart';
import '../../../widgets/animated_menu_portal.dart';

/// Whether the text is so large that a card's controls no longer fit side by side.
bool profileTextIsLarge(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(1) > 1.5;

/// One thing the viewer can do from a card.
class ProfileAct {
  const ProfileAct({
    required this.label,
    required this.icon,
    required this.onTap,
    this.danger = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final bool danger;
}

/// An outlined control that answers hover, press and keyboard focus.
class _Outlined extends StatefulWidget {
  const _Outlined({
    required this.semanticLabel,
    required this.onTap,
    required this.child,
    this.expanded,
  });

  final String semanticLabel;
  final VoidCallback onTap;
  final Widget child;
  final bool? expanded;

  @override
  State<_Outlined> createState() => _OutlinedState();
}

class _OutlinedState extends State<_Outlined> {
  bool _hovered = false;
  bool _focused = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final lit = _hovered || _pressed || widget.expanded == true;
    return Semantics(
      button: true,
      container: true,
      expanded: widget.expanded,
      label: widget.semanticLabel,
      excludeSemantics: true,
      onTap: widget.onTap,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowHoverHighlight: (on) => setState(() => _hovered = on),
        onShowFocusHighlight: (on) => setState(() => _focused = on),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) => widget.onTap(),
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: () {
            AppHaptics.selection();
            widget.onTap();
          },
          child: AnimatedContainer(
            duration: AppMotion.reduced(context, AppMotion.fast),
            curve: AppMotion.entrance,
            decoration: BoxDecoration(
              color: lit
                  ? AppRaisedSurfaceScope.wash(tokens, pressed: _pressed)
                  : Colors.transparent,
              border: Border.all(
                color: _focused ? tokens.focusRing : tokens.borderSubtle,
                width: _focused ? 2 : 1,
                strokeAlign: BorderSide.strokeAlignInside,
              ),
              borderRadius: BorderRadius.circular(AppRadii.control),
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// A square icon button as tall as the button it sits beside.
class ProfileSquareButton extends StatelessWidget {
  const ProfileSquareButton({
    super.key,
    required this.icon,
    required this.semanticLabel,
    required this.tooltip,
    required this.onTap,
    this.expanded,
  });

  final IconData icon;
  final String semanticLabel;
  final String tooltip;
  final VoidCallback onTap;

  /// Whether what this button opens is open; null for one that opens nothing.
  final bool? expanded;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: _Outlined(
        semanticLabel: semanticLabel,
        onTap: onTap,
        expanded: expanded,
        child: SizedBox.square(
          dimension: AppTouchTargets.of(context)
              ? AppSizes.rowTouch
              : AppSizes.controlMd,
          child: Icon(icon, size: AppSizes.icon16, color: tokens.textPrimary),
        ),
      ),
    );
  }
}

/// [acts] two to a row; an odd one out goes first, across the whole row. Under
/// large text each has its own.
class ProfileActTiles extends StatelessWidget {
  const ProfileActTiles(this.acts, {super.key});

  final List<ProfileAct> acts;

  @override
  Widget build(BuildContext context) {
    final large = profileTextIsLarge(context);
    final lone = large ? acts.length : acts.length % 2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppSpacing.s8,
      children: [
        for (final act in acts.take(lone)) _ActTile(act),
        for (var i = lone; i < acts.length; i += 2)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: AppSpacing.s8,
              children: [
                Expanded(child: _ActTile(acts[i])),
                Expanded(child: _ActTile(acts[i + 1])),
              ],
            ),
          ),
      ],
    );
  }
}

class _ActTile extends StatelessWidget {
  const _ActTile(this.act);

  final ProfileAct act;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return _Outlined(
      semanticLabel: act.label,
      onTap: act.onTap,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: AppTouchTargets.of(context)
              ? AppSpacing.s48
              : AppSizes.controlMd,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.s8,
            vertical: AppSpacing.s4,
          ),
          child: Row(
            spacing: AppSpacing.s8,
            children: [
              Icon(
                act.icon,
                size: AppSizes.icon16,
                color: act.danger ? tokens.dangerText : tokens.textSecondary,
              ),
              Expanded(
                child: Text(
                  act.label,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.caption.copyWith(
                    color: act.danger ? tokens.dangerText : tokens.textPrimary,
                    fontWeight: AppWeights.medium,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// [acts] as menu rows, a dangerous one behind a hairline.
class ProfileActRows extends StatelessWidget {
  const ProfileActRows(this.acts, {super.key, this.onPicked});

  final List<ProfileAct> acts;

  /// Runs before the act itself, to close what holds the rows.
  final VoidCallback? onPicked;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final act in acts) ...[
        if (act.danger) const AppMenuDivider(),
        AppMenuItem(
          label: act.label,
          leading: act.icon,
          tone: act.danger ? AppMenuItemTone.danger : AppMenuItemTone.normal,
          onTap: () {
            onPicked?.call();
            act.onTap();
          },
        ),
      ],
    ],
  );
}

/// Hangs [acts] off the control [builder] draws: an anchored menu, which on a
/// phone's sheet would float under the thumb, so there [onExpand] opens them
/// in place instead.
class ProfileActMenu extends StatefulWidget {
  const ProfileActMenu({
    super.key,
    required this.acts,
    required this.builder,
    this.onExpand,
  });

  final List<ProfileAct> acts;
  final Widget Function(BuildContext context, VoidCallback open) builder;
  final VoidCallback? onExpand;

  @override
  State<ProfileActMenu> createState() => _ProfileActMenuState();
}

class _ProfileActMenuState extends State<ProfileActMenu> {
  final _controller = AnimatedMenuController();

  @override
  Widget build(BuildContext context) => AnchoredMenu(
    controller: _controller,
    menu: AppMenu(
      width: 220,
      children: [ProfileActRows(widget.acts, onPicked: _controller.hide)],
    ),
    child: widget.builder(context, widget.onExpand ?? _controller.toggle),
  );
}
