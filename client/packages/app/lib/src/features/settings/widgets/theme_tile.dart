// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one way a theme is offered: a button with its preview and its name,
/// ringed and ticked while in use, its menu on right click, long press and
/// the menu key.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/theme_gallery.dart';
import '../providers/theme_pictures.dart';
import 'theme_broken_placeholder.dart';
import 'theme_menu.dart';
import 'theme_menu_region.dart';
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

/// What a tile can do, the same for every tile of a page.
class ThemeTileActions {
  const ThemeTileActions({
    required this.enabled,
    required this.onUse,
    this.menu,
    this.onKeep,
  });

  /// False while an action runs: a tile keeps focus but does nothing.
  final bool enabled;
  final ValueChanged<ThemeEntry> onUse;

  /// Null where themes are only picked.
  final ThemeMenu? menu;
  final ValueChanged<ThemeEntry>? onKeep;
}

/// A theme in the grid.
class ThemeTile extends ConsumerWidget {
  const ThemeTile({
    super.key,
    required this.entry,
    required this.worn,
    required this.actions,
    this.focusNode,
  });

  final ThemeEntry entry;
  final bool worn;
  final ThemeTileActions actions;
  final FocusNode? focusNode;

  /// Edit, share and remove live in these menus, so their button always shows.
  bool get _menuStays => switch (entry.kind) {
    ThemeKind.mine || ThemeKind.unsaved || ThemeKind.space => true,
    ThemeKind.official || ThemeKind.plain => false,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final picture = entry.slot?.picture;
    final missing =
        picture != null &&
        ref.watch(
          themePictureProvider(
            picture,
          ).select((p) => p.hasValue && p.requireValue == null),
        );
    final items = actions.menu?.itemsFor(entry);
    final touch = AppTouchTargets.of(context);
    return ThemeTileButton(
      entry: entry,
      worn: worn,
      actions: actions,
      focusNode: focusNode,
      note: missing ? 'Picture missing' : null,
      builder: (context, frame, active) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.s8,
        children: [
          frame,
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    ExcludeSemantics(child: _name(tokens)),
                    if (missing)
                      ExcludeSemantics(
                        child: _caption(tokens, 'Picture missing'),
                      )
                    else
                      ?_second(tokens),
                  ],
                ),
              ),
              if (items != null && (_menuStays || !touch))
                Visibility(
                  visible: _menuStays || active,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  maintainInteractivity: true,
                  // A screen reader has no hover to bring it out with.
                  maintainSemantics: true,
                  child: ThemeMenuKebab(
                    key: Key('theme-menu-${entry.id}'),
                    label: 'More for ${entry.name}',
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _name(AppTokens tokens) => Tooltip(
    message: entry.name,
    excludeFromSemantics: true,
    child: Text(
      entry.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppText.ui.copyWith(
        color: entry.broken == null ? tokens.textPrimary : tokens.textSecondary,
        fontWeight: AppWeights.medium,
      ),
    ),
  );

  Widget? _second(AppTokens tokens) {
    if (entry.isSpaceDefault) {
      return ExcludeSemantics(
        child: Row(
          key: const Key('theme-space-default'),
          spacing: AppSpacing.s4,
          children: [
            Icon(
              AppIcons.pin,
              size: AppSizes.icon12,
              color: tokens.textSecondary,
            ),
            Expanded(
              child: _caption(tokens, spaceDefaultLine(entry.author), lines: 2),
            ),
          ],
        ),
      );
    }
    if (entry.kind == ThemeKind.unsaved) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: AppSpacing.s8,
        children: [
          const AppBadge(variant: AppBadgeVariant.warn, label: 'Not saved'),
          AppButton(
            key: Key('theme-keep-${entry.id}'),
            label: 'Save',
            semanticLabel: 'Save ${entry.name}',
            size: AppButtonSize.sm,
            disabled: !actions.enabled,
            onPressed: () => actions.onKeep?.call(entry),
          ),
        ],
      );
    }
    final author = entry.author;
    return author == null
        ? null
        : ExcludeSemantics(child: _caption(tokens, author));
  }

  Widget _caption(AppTokens tokens, String text, {int lines = 1}) => Text(
    text,
    maxLines: lines,
    overflow: TextOverflow.ellipsis,
    style: AppText.caption.copyWith(color: tokens.textSecondary),
  );
}

String spaceDefaultLine(String? author) =>
    author == null ? 'Space default' : 'Space default, by $author';

/// A small preview with its name under it: for the quick row.
class ThemeQuickTile extends StatelessWidget {
  const ThemeQuickTile({
    super.key,
    required this.entry,
    required this.worn,
    required this.actions,
    this.focusNode,
    this.reserveTwoLines = false,
  });

  final ThemeEntry entry;
  final bool worn;
  final ThemeTileActions actions;
  final FocusNode? focusNode;

  /// Keeps the row's height when another name in it needs two lines.
  final bool reserveTwoLines;

  static final nameStyle = AppText.caption.copyWith(
    fontWeight: AppWeights.medium,
  );

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return ThemeTileButton(
      entry: entry,
      worn: worn,
      actions: actions,
      focusNode: focusNode,
      radius: AppRadii.control,
      builder: (context, frame, _) => ExcludeSemantics(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: AppSpacing.s8,
          children: [
            frame,
            Tooltip(
              message: entry.name,
              excludeFromSemantics: true,
              child: Stack(
                alignment: Alignment.topCenter,
                children: [
                  if (reserveTwoLines) Text('\n', style: nameStyle),
                  Text(
                    entry.name,
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: nameStyle.copyWith(
                      color: worn ? tokens.textPrimary : tokens.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The button both tiles are: name, state, focus ring, tap and menu.
class ThemeTileButton extends StatefulWidget {
  const ThemeTileButton({
    super.key,
    required this.entry,
    required this.worn,
    required this.actions,
    required this.builder,
    this.focusNode,
    this.note,
    this.radius = AppRadii.card,
  });

  final ThemeEntry entry;
  final bool worn;
  final ThemeTileActions actions;

  /// Lays out the framed preview; [active] while the pointer or focus is on it.
  final Widget Function(BuildContext context, Widget frame, bool active)
  builder;
  final FocusNode? focusNode;

  /// More for a screen reader, after the name.
  final String? note;
  final double radius;

  @override
  State<ThemeTileButton> createState() => _ThemeTileButtonState();
}

class _ThemeTileButtonState extends State<ThemeTileButton> {
  bool _hovered = false;
  bool _focused = false;

  ThemeEntry get _entry => widget.entry;
  bool get _usable => widget.actions.enabled && _entry.slot != null;

  void _use() {
    if (_usable) widget.actions.onUse(_entry);
  }

  String get _label {
    final broken = _entry.broken;
    return [
      _entry.name,
      if (_entry.isSpaceDefault)
        spaceDefaultLine(_entry.author)
      else if (_entry.author case final author?)
        'by $author',
      ?widget.note,
      if (broken != null)
        '${ThemeBrokenPlaceholder.reason(broken)} It cannot be used',
    ].join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final slot = _entry.slot;
    final frame = Stack(
      clipBehavior: Clip.none,
      children: [
        ThemeFrame(
          ringed: widget.worn,
          focused: _focused,
          radius: widget.radius,
          child: slot == null
              ? ThemeBrokenPlaceholder(broken: _entry.broken!)
              : ThemePreview(slot: slot),
        ),
        if (widget.worn)
          Positioned(
            right: widget.radius == AppRadii.card
                ? AppSpacing.s8
                : AppSpacing.s4,
            top: widget.radius == AppRadii.card ? AppSpacing.s8 : AppSpacing.s4,
            child: ExcludeSemantics(
              child: ThemeTick(
                size: widget.radius == AppRadii.card
                    ? AppSizes.icon24
                    : AppSizes.icon20,
              ),
            ),
          ),
      ],
    );
    final menu = widget.actions.menu;
    return ThemeMenuRegion(
      items: menu?.itemsFor(_entry),
      enabled: widget.actions.enabled,
      sheetHeader: menu == null ? null : (_) => menu.sheetHeader(_entry),
      child: Semantics(
        container: true,
        button: true,
        enabled: _usable,
        selected: widget.worn,
        label: _label,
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
            onTap: _entry.slot == null ? null : _use,
            child: widget.builder(context, frame, _hovered || _focused),
          ),
        ),
      ),
    );
  }
}
