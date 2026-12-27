// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A theme in the grid of the Themes page: its preview, its name, who made it
/// and its menu.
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
import 'theme_tile_button.dart';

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

  /// Null where the Space default is picked.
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
    final slot = entry.slot;
    return ThemeTileButton(
      label: themeTileLabel(entry, note: missing ? 'Picture missing' : null),
      preview: slot == null
          ? ThemeBrokenPlaceholder(broken: entry.broken!)
          : ThemePreview(slot: slot),
      onUse: slot == null ? null : () => actions.onUse(entry),
      worn: worn,
      enabled: actions.enabled,
      focusNode: focusNode,
      menuItems: items,
      menuHeader: (_) => actions.menu!.sheetHeader(entry),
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

/// What a screen reader says for [entry]'s tile, [note] last.
String themeTileLabel(ThemeEntry entry, {String? note}) => [
  entry.name,
  if (entry.isSpaceDefault)
    spaceDefaultLine(entry.author)
  else if (entry.author case final author?)
    'by $author',
  ?note,
  if (entry.broken case final broken?)
    '${ThemeBrokenPlaceholder.reason(broken)} It cannot be used',
].join(', ');
