// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A floating menu and its parts: a context menu, a dropdown, a command
/// palette result list, and the right-click/long-press sheet share this one
/// body.
///
/// [AppMenu] is one of exactly two places in this system allowed a shadow
/// ([AppShadows.menu]) rather than a hairline, because it is the one thing
/// here that is genuinely above the plane rather than part of it.
///
/// Its outer edge is [AppTokens.borderStrong], the case that token's own doc
/// names: "a menu against the surface it floats over". It was drawn in
/// `borderSubtle` until 2026-07-27, which left `borderStrong` referenced by no
/// widget at all and every edge in the app at the same weakest hairline. In
/// dark that edge went from 1.38:1 against the surface below it to 3.76:1, and
/// in true black from 1.62:1 to 4.48:1. A menu is unambiguously a UI component
/// rather than an incidental separator, so unlike the in-pane hairlines
/// discussed in `contrast_test.dart` it is not exempt from the 3:1 of WCAG
/// 1.4.11 - light did not reach it either, at 1.55:1, until 2026-08-25
/// darkened [AppTokens.borderStrong] to reach 3.11:1 against the same surface.
library;

import 'package:flutter/material.dart';

import '../../app_haptics.dart';
import '../../app_icons.dart';
import '../../app_metrics.dart';
import '../../app_motion.dart';
import '../../app_tokens.dart';
import '../../app_typography.dart';
import '../../press_tracking.dart';
import '../../touch_targets.dart';
import 'default_mark.dart';
import 'list_row_scopes.dart';
import 'menu_cascade.dart';
import 'menu_width.dart';
import 'sheet_dialog_scope.dart';

/// The height the screen leaves a menu, set by whatever places it.
///
/// An [AppMenu] with no `maxHeight` of its own scrolls inside this.
/// A null [height] lifts any room set above, for a panel that sizes itself.
class AppMenuRoom extends InheritedWidget {
  const AppMenuRoom({super.key, required this.height, required super.child});

  final double? height;

  static double? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppMenuRoom>()?.height;

  @override
  bool updateShouldNotify(AppMenuRoom old) => height != old.height;
}

/// A floating container for [AppMenuItem], [AppMenuLabel] and
/// [AppMenuDivider] children.
///
/// [floating] (default `true`, matching the source) toggles [AppShadows.menu];
/// a non-floating menu still gets the hairline border but sits flush rather
/// than lifted, for a menu embedded inline rather than popped over content.
class AppMenu extends StatelessWidget {
  const AppMenu(
      {super.key,
      required this.children,
      this.width = 250,
      this.floating = true,
      this.padding = const EdgeInsets.all(6),
      this.maxHeight});

  final List<Widget> children;
  final double width;
  final bool floating;

  /// Zero for a card whose sections draw their own insets, like a profile.
  final EdgeInsetsGeometry padding;

  /// Caps the card's height; past it the items scroll inside the card's border.
  final double? maxHeight;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final room = AppMenuRoom.of(context);
    final cap = maxHeight == null
        ? room
        : (room == null ? maxHeight : (room < maxHeight! ? room : maxHeight));

    return AppDensityAtOpen(
      child: Builder(
        builder: (context) => _card(
          tokens,
          cap,
          appMenuWidth(context, width, children),
        ),
      ),
    );
  }

  Widget _card(AppTokens tokens, double? cap, double width) {
    return Semantics(
      container: true,
      child: Container(
        width: width,
        // Content laid flush at an edge (a profile banner) must not paint past the rounded corners.
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: tokens.surfaceRaised,
          borderRadius: BorderRadius.circular(AppRadii.card),
          boxShadow: floating ? AppShadows.menu : null,
        ),
        // Drawn over the children so a flush banner cannot cover the border at the corners.
        foregroundDecoration: BoxDecoration(
          border: Border.all(color: tokens.borderStrong),
          borderRadius: BorderRadius.circular(AppRadii.card),
        ),
        // The default 6 is literal in the source, not on the --space-* grid.
        padding: const EdgeInsets.all(1).add(padding),
        constraints: cap == null ? null : BoxConstraints(maxHeight: cap),
        child: Material(
          type: MaterialType.transparency,
          child: AppRaisedSurfaceScope(
            child: AppMenuCascade(
              child: cap == null
                  ? Column(mainAxisSize: MainAxisSize.min, children: children)
                  : SingleChildScrollView(
                      child: Column(
                          mainAxisSize: MainAxisSize.min, children: children),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The body for a [showAppSheet] call whose content is a list of
/// [AppMenuItem]s: [AppMenu]'s own card is right for a menu floating beside a
/// cursor and wrong inside a bottom sheet, which already draws its own
/// surface and drag handle - nesting [AppMenu] there doubles the chrome and
/// its fixed [width] leaves dead space either side on a phone.
///
/// Inside a phone's bottom sheet this drops the card entirely and lets [children] span
/// the sheet's own full width; [AppMenuItem]'s `Row` already fills whatever
/// width it is given, so nothing here has to force it. Anywhere else, a
/// dialog or a popover, it renders the ordinary floating [AppMenu], decided by
/// the surface it is in and not the window's width of the moment - pass `bare: true` to [showAppSheet] alongside this,
/// or the dialog's own panel nests around the card a second time.
class AppSheetMenu extends StatelessWidget {
  const AppSheetMenu({super.key, required this.children, this.width = 250});

  final List<Widget> children;

  /// [AppMenu]'s floating width once this renders as a dialog; unused on a
  /// compact layout, where the sheet decides the width instead.
  final double width;

  @override
  Widget build(BuildContext context) {
    if (!SheetBottomScope.of(context)) {
      return AppMenu(width: width, children: children);
    }
    return AppDensityAtOpen(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.s8,
          0,
          AppSpacing.s8,
          AppSpacing.s8,
        ),
        child: AppMenuCascade(
          swap: true,
          child: Column(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ),
    );
  }
}

/// An uppercase micro section label inside an [AppMenu] ("Channel", "Danger
/// zone").
class AppMenuLabel extends StatelessWidget {
  const AppMenuLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;

    return Padding(
      // '8px 10px 6px' in the source: asymmetric top/bottom, literal rather
      // than on the --space-* grid.
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
      // Full width, or a menu's column centres it over the left-aligned rows.
      child: SizedBox(
        width: double.infinity,
        // Its own node, or a menu of one row reads title and row as one button.
        child: Semantics(
          container: true,
          child: Text(
            text.toUpperCase(),
            style: AppText.label.copyWith(color: tokens.textSecondary),
          ),
        ),
      ),
    );
  }
}

/// A sentence-case caveat under a menu's choices - a readable line or two, not
/// the caps micro-label [AppMenuLabel] is. Kept a separate widget because a
/// whole explanation set in caps with tracking is a wall, not a footnote.
class AppMenuFootnote extends StatelessWidget {
  const AppMenuFootnote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      child: Text(
        text,
        style: AppText.caption.copyWith(color: tokens.textSecondary),
      ),
    );
  }
}

/// A hairline divider between groups of [AppMenuItem]s.
class AppMenuDivider extends StatelessWidget {
  const AppMenuDivider({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;

    return Padding(
      // '5px 8px' in the source, literal rather than on the --space-* grid.
      padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 8),
      child: Container(height: 1, color: tokens.borderSubtle),
    );
  }
}

/// The tone an [AppMenuItem] renders in.
enum AppMenuItemTone { normal, danger }

/// One row inside an [AppMenu]: an optional leading icon, a label, and
/// optional trailing content (a shortcut hint, a chevron for [submenu]).
///
/// [touch] raises the row to [AppSizes.rowTouchMenu] (44, the touch minimum)
/// and widens the leading gap to
/// `space-12`; the pointer row is 34px, which matches [AppSizes.controlMd]
/// exactly. Left unset it follows [AppTouchTargets.of].
class AppMenuItem extends StatefulWidget {
  const AppMenuItem({
    super.key,
    required this.label,
    this.detail,
    this.leading,
    this.leadingWidget,
    this.trailing,
    this.submenu = false,
    this.selected = false,
    this.isDefault = false,
    this.highlighted = false,
    this.tone = AppMenuItemTone.normal,
    this.touch,
    this.wraps = false,
    this.onTap,
    this.semanticLabel,
    this.onPointerEnter,
    this.onPointerExit,
  });

  final String label;

  /// What [label] stands for, under it, where the name alone does not say.
  final String? detail;
  final IconData? leading;

  /// A leading widget that is not an icon, such as a colour swatch. Wins over [leading].
  final Widget? leadingWidget;
  final Widget? trailing;

  /// Adds a trailing chevron affordance for a row that opens a submenu.
  /// Combines with [trailing] rather than replacing it, matching the source's
  /// `{trailing}{submenu && <chevron>}`.
  final bool submenu;

  /// The current-value background (`accentSoft`). Also draws a trailing check
  /// unless a [trailing] widget takes that slot, so the choice never rests on
  /// a tint.
  final bool selected;

  /// Carries the "Default" mark at the end of the row, before a trailing check or icon.
  final bool isDefault;

  /// Holds the hover fill while something this row opened is showing.
  final bool highlighted;
  final AppMenuItemTone tone;

  /// Null means "whatever this subtree is at", read from [AppTouchTargets].
  final bool? touch;

  /// Lets a label too long for the widest menu, as under large text, take a
  /// second line instead of being cut.
  final bool wraps;
  final VoidCallback? onTap;
  final String? semanticLabel;

  /// Replaces the default of closing the menu's open submenu, for a row that opens one.
  final VoidCallback? onPointerEnter;
  final VoidCallback? onPointerExit;

  @override
  State<AppMenuItem> createState() => _AppMenuItemState();
}

/// [AppMenuItem.detail] under its name, for a menu row built another way too.
class AppNameAndDetail extends StatelessWidget {
  const AppNameAndDetail({super.key, required this.name, required this.detail});

  final Widget name;
  final String detail;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          name,
          Text(
            detail,
            style: AppText.caption.copyWith(
              color: Theme.of(context).extension<AppTokens>()!.textSecondary,
              // Material's own menu style would make it bold.
              fontWeight: AppWeights.regular,
            ),
          ),
        ],
      );
}

class _AppMenuItemState extends State<AppMenuItem> with PressTracking {
  bool _hovered = false;
  bool _focused = false;

  Color _toneColor(AppTokens tokens) => switch (widget.tone) {
        AppMenuItemTone.normal => tokens.textPrimary,
        AppMenuItemTone.danger => tokens.dangerText,
      };

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final active = widget.onTap != null;

    return Semantics(
      label: widget.semanticLabel ??
          defaultChoiceSemantics(widget.label, isDefault: widget.isDefault),
      hint: widget.detail,
      button: true,
      selected: widget.selected,
      enabled: active,
      child: FocusableActionDetector(
        enabled: active,
        mouseCursor: active ? SystemMouseCursors.click : MouseCursor.defer,
        onShowHoverHighlight: (v) => setState(() => _hovered = v),
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: !active
            ? const <Type, Action<Intent>>{}
            : <Type, Action<Intent>>{
                ActivateIntent: CallbackAction<ActivateIntent>(
                  onInvoke: (_) => widget.onTap!(),
                ),
              },
        child: MouseRegion(
          onEnter: (_) => _pointerEntered(),
          onExit: (_) => widget.onPointerExit?.call(),
          child: GestureDetector(
            onTapDown: active ? (_) => setPressed(true) : null,
            onTapUp: active ? (_) => setPressed(false) : null,
            onTapCancel: active ? () => setPressed(false) : null,
            onTap: active
                ? () {
                    AppHaptics.selection();
                    widget.onTap!();
                  }
                : null,
            child: _content(tokens, active),
          ),
        ),
      ),
    );
  }

  void _pointerEntered() {
    final onEnter = widget.onPointerEnter;
    if (onEnter != null) return onEnter();
    AppMenuCascade.maybeOf(context, listen: false)?.closePanel();
  }

  /// A wash of the text colour, so a hovered row lifts off the menu in every
  /// theme; surfaceSunken read as a hole in a dark menu.
  Color _fill(AppTokens tokens) {
    if (widget.selected) return tokens.accentSoft;
    if (pressed) return AppRaisedSurfaceScope.wash(tokens, pressed: true);
    return _hovered || widget.highlighted
        ? AppRaisedSurfaceScope.wash(tokens, pressed: false)
        : Colors.transparent;
  }

  Widget? _trailingIcon(AppTokens tokens) {
    if (widget.trailing != null) return widget.trailing;
    if (!widget.selected) return null;
    return Icon(AppIcons.check, size: AppSizes.icon16, color: tokens.accent);
  }

  Widget _content(AppTokens tokens, bool active) {
    final touch = widget.touch ?? AppTouchTargets.of(context);
    // An item with no action is dimmed throughout, so it cannot pass for one that works.
    final ink = active ? _toneColor(tokens) : tokens.textDisabled;
    // The source dims the icon to text-secondary for the normal tone even
    // though the label is text-primary; danger keeps icon and label in step.
    final iconInk = active && widget.tone == AppMenuItemTone.normal
        ? tokens.textSecondary
        : ink;
    final trailing = _trailingIcon(tokens);
    final height = touch ? AppSizes.rowTouchMenu : AppSizes.controlMd;
    final detail = widget.detail;
    final grows = widget.wraps || widget.isDefault || detail != null;
    final name = Text(
      widget.label,
      maxLines: widget.wraps && !widget.isDefault ? 2 : null,
      overflow: widget.isDefault ? null : TextOverflow.ellipsis,
      style: (touch ? AppText.body : AppText.ui).copyWith(color: ink),
    );

    // The tint rides AppListRow's fast hover clock; density is still layout.
    return AnimatedContainer(
      duration: AppMotion.reduced(context, AppMotion.fast),
      curve: AppMotion.entrance,
      height: grows ? null : height,
      constraints: grows ? BoxConstraints(minHeight: height) : null,
      padding: EdgeInsets.symmetric(
        horizontal: 10,
        vertical: detail == null ? 0 : AppSpacing.s8,
      ),
      decoration: BoxDecoration(
        color: _fill(tokens),
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      foregroundDecoration: _focused
          ? BoxDecoration(
              border: Border.all(color: tokens.focusRing, width: 2),
              borderRadius: BorderRadius.circular(AppRadii.control),
            )
          : null,
      child: Row(
        spacing: touch ? AppSpacing.s12 : AppSpacing.s8,
        children: [
          if (widget.leadingWidget != null)
            ExcludeSemantics(child: widget.leadingWidget)
          else if (widget.leading != null)
            Icon(widget.leading, size: AppSizes.icon16, color: iconInk),
          Expanded(
            // Excluded because the Semantics wrapper above already names this
            // item; merging the two doubles the announcement.
            child: ExcludeSemantics(
              child: AppDefaultMarked(
                isDefault: widget.isDefault,
                name: detail == null
                    ? name
                    : AppNameAndDetail(name: name, detail: detail),
              ),
            ),
          ),
          if (trailing != null || widget.submenu)
            Row(
              mainAxisSize: MainAxisSize.min,
              // 6 is literal in the source, not on the --space-* grid.
              spacing: 6,
              children: [
                if (trailing != null) trailing,
                if (widget.submenu)
                  Icon(AppIcons.chevronRight,
                      size: 12, color: tokens.textSecondary),
              ],
            ),
        ],
      ),
    );
  }
}
