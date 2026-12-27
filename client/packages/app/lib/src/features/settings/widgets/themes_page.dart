// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Settings > Appearance > Themes: every theme once, in named groups, one tap
/// to use. The same page fills one slot (Light theme, Dark theme) and picks
/// the Space default.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../providers/resolved_theme.dart';
import '../providers/theme_draft.dart';
import '../providers/theme_gallery.dart';
import '../providers/theme_gallery_actions.dart';
import '../providers/theme_slot.dart';
import '../providers/theme_store.dart';
import '../providers/theme_trial.dart';
import 'settings_section_header.dart';
import 'settings_sub_pages.dart';
import 'settings_toggle_row.dart';
import 'theme_editor_page.dart';
import 'theme_menu.dart';
import 'theme_section_header.dart';
import 'theme_tile.dart';
import 'theme_tile_rows.dart';
import 'theme_trial_button.dart';

/// Opened from Appearance or `?page=themes`; [kind] shows one kind only, for
/// the slot of that kind.
SettingsSubPage themesSubPage([Brightness? kind]) => SettingsSubPage(
  id: kind == null ? 'themes' : 'themes-${kind.name}',
  title: switch (kind) {
    null => 'Themes',
    Brightness.light => 'Light theme',
    Brightness.dark => 'Dark theme',
  },
  backLabel: 'Back to Appearance',
  urlId: 'themes',
  actions: (context) => [
    if (ThemeTrialButton.fitsHeader(context)) ...[
      ThemeTrialButton(kind: kind),
      const SizedBox(width: AppSpacing.s8),
    ],
  ],
  builder: (_) => ThemesPage(kind: kind),
);

class ThemesPage extends ConsumerStatefulWidget {
  const ThemesPage({super.key, this.kind, this.picksDefault = false});

  final Brightness? kind;

  /// A tap makes a theme the Space default instead of wearing it.
  final bool picksDefault;

  @override
  ConsumerState<ThemesPage> createState() => _ThemesPageState();
}

class _ThemesPageState extends ConsumerState<ThemesPage> {
  late final _actions = ThemeGalleryActions(
    ProviderScope.containerOf(context, listen: false),
  );
  final _scroll = ScrollController();

  /// On the tile in use, for the way back from trying themes.
  final _wornFocus = FocusNode(debugLabel: 'theme in use');

  @override
  void initState() {
    super.initState();
    // The app holds the list all session, so only a re-read on open shows what members shared since.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ref.read(spaceThemesProvider).isLoading) return;
      ref.invalidate(spaceThemesProvider);
    });
  }

  @override
  void dispose() {
    // The page can go while a theme is tried, by a link or the browser's Back.
    final trial = _trial;
    if (trial != null) scheduleMicrotask(trial.end);
    _scroll.dispose();
    _wornFocus.dispose();
    super.dispose();
  }

  /// A failure shows at the top, so the page goes there to show it.
  void _showError(ThemeGalleryStatus? before, ThemeGalleryStatus now) {
    if (now.error == null || now.error == before?.error) return;
    if (!_scroll.hasClients || _scroll.offset == 0) return;
    final duration = AppMotion.reduced(context, AppMotion.slow);
    if (duration == Duration.zero) {
      _scroll.jumpTo(0);
    } else {
      unawaited(
        _scroll.animateTo(0, duration: duration, curve: AppMotion.entrance),
      );
    }
  }

  /// The running trial, which ends with this page.
  ThemeTrialController? _trial;

  void _afterTrial(ThemeTrial? before, ThemeTrial? now) {
    if ((before == null) == (now == null)) return;
    _trial = now == null ? null : ref.read(themeTrialProvider.notifier);
    SettingsSubPages.maybeOf(
      context,
    )?.setGuard(now == null ? null : _TrialGuard(_trial!));
    if (now != null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _wornFocus.context != null) _wornFocus.requestFocus();
    });
  }

  void _openEditor(ThemeEditorSeed? seed) =>
      SettingsSubPages.of(context).push(themeEditorSubPage(seed));

  void _use(ThemeEntry entry) => unawaited(
    widget.picksDefault
        ? _actions.setDefault(entry)
        : _actions.use(entry.slot!, Theme.of(context).brightness),
  );

  @override
  Widget build(BuildContext context) {
    final gallery = ref.watch(themeGalleryProvider).only(widget.kind);
    ref.watch(spaceThemePictureHoldProvider);
    ref.listen(themeGalleryStatusProvider, _showError);
    ref.listen<ThemeTrial?>(themeTrialProvider, _afterTrial);
    final status = ref.watch(themeGalleryStatusProvider);
    final chosen = ref.watch(chosenThemeProvider);
    final kind = widget.kind;
    final worn = kind == null
        ? chosen.showing(Theme.of(context).brightness)
        : chosen.slot(kind);
    final marked = widget.picksDefault
        ? gallery.spaceDefault
        : gallery.entryOf(worn);
    final actions = ThemeTileActions(
      enabled: !status.busy,
      onUse: _use,
      onKeep: (entry) => unawaited(_actions.keep(entry.slot!)),
      menu: widget.picksDefault
          ? null
          : ThemeMenu(
              actions: _actions,
              me: ref.watch(meProvider).valueOrNull,
              openEditor: _openEditor,
            ),
    );
    Widget tile(ThemeEntry entry) => ThemeTile(
      key: Key('theme-${entry.id}'),
      entry: entry,
      worn: identical(entry, marked),
      actions: actions,
      focusNode: identical(entry, marked) ? _wornFocus : null,
    );
    return LayoutBuilder(
      builder: (context, box) {
        final columns = box.maxWidth >= kThemeWideFrom ? 3 : 2;
        return ClipRect(
          clipper: const _RingRoom(),
          child: CustomScrollView(
            key: const Key('themes-page-list'),
            clipBehavior: Clip.none,
            controller: _scroll,
            slivers: [
              if (status.error case final error?)
                _box(
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.s8),
                    child: AppErrorState(
                      key: const Key('themes-page-error'),
                      message: error.message,
                      detail: error.detail,
                      onDismiss: ref
                          .read(themeGalleryStatusProvider.notifier)
                          .dismiss,
                    ),
                  ),
                ),
              if (widget.picksDefault)
                _box(_none(chosen: marked == null))
              else if (!ThemeTrialButton.fitsHeader(context))
                _box(
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.s8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: ThemeTrialButton(kind: kind),
                    ),
                  ),
                ),
              if (gallery.official.isNotEmpty) ...[
                _box(const ThemeSectionHeader(title: 'Made by slim-m')),
                ThemeTileRows(
                  columns: columns,
                  children: [for (final e in gallery.official) tile(e)],
                ),
              ],
              _box(const ThemeSectionHeader(title: 'Plain')),
              ThemeTileRows(
                columns: columns,
                children: [for (final e in gallery.plain) tile(e)],
              ),
              ..._yours(gallery, columns, tile, enabled: !status.busy),
              ..._space(gallery, columns, tile, followed: chosen.followed),
              _box(SizedBox(height: SettingsSubPages.bottomInsetOf(context))),
            ],
          ),
        );
      },
    );
  }

  Widget _box(Widget child) => SliverToBoxAdapter(child: child);

  /// Picking mode's first choice: members start with Light and Dark.
  Widget _none({required bool chosen}) => SettingsSectionCard(
    topGap: AppSpacing.s8,
    children: [
      AppListRow(
        key: const Key('theme-default-none'),
        label: 'None',
        selected: chosen,
        trailing: chosen ? const Icon(AppIcons.check) : null,
        onTap: chosen ? () {} : () => unawaited(_actions.setDefault(null)),
      ),
    ],
  );

  List<Widget> _yours(
    ThemeGallery gallery,
    int columns,
    Widget Function(ThemeEntry) tile, {
    required bool enabled,
  }) {
    final own = [if (!widget.picksDefault) ...gallery.unsaved, ...gallery.mine];
    if (widget.picksDefault && own.isEmpty) return const [];
    final size = AppTouchTargets.of(context)
        ? AppButtonSize.md
        : AppButtonSize.sm;
    return [
      _box(
        ThemeSectionHeader(
          title: 'Yours',
          actions: [
            if (!widget.picksDefault) ...[
              AppButton(
                key: const Key('theme-open-file'),
                label: 'Open file',
                size: size,
                disabled: !enabled,
                onPressed: () => unawaited(_actions.openFile()),
              ),
              AppButton(
                key: const Key('theme-new'),
                label: 'New',
                size: size,
                disabled: !enabled,
                onPressed: () => _openEditor(null),
              ),
            ],
          ],
        ),
      ),
      if (own.isEmpty)
        _box(
          const ThemeEmptyTile(
            key: Key('theme-yours-empty'),
            title: 'No themes yet.',
            next: 'Make one, or open a theme file.',
          ),
        )
      else
        ThemeTileRows(
          columns: columns,
          children: [for (final e in own) tile(e)],
        ),
    ];
  }

  List<Widget> _space(
    ThemeGallery gallery,
    int columns,
    Widget Function(ThemeEntry) tile, {
    required ThemeSlot? followed,
  }) {
    final standard = gallery.spaceDefault;
    return [
      _box(const ThemeSectionHeader(title: 'From this Space')),
      if (standard != null && !widget.picksDefault)
        _box(
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.s16),
            child: SettingsSectionCard(
              topGap: 0,
              children: [
                SettingsToggleRow(
                  key: const Key('theme-follow'),
                  label: 'Follow Space default',
                  description:
                      'Use ${standard.name}, and change when an admin changes it.',
                  semanticLabel: 'Follow Space default',
                  value: followed != null,
                  onChanged: (on) => unawaited(_actions.follow(on)),
                ),
              ],
            ),
          ),
        ),
      switch (gallery.spaceState) {
        SpaceThemesState.failed => _box(
          AppErrorState(
            key: const Key('themes-space-error'),
            message: "Could not load this Space's themes.",
            onRetry: () => ref.invalidate(spaceThemesProvider),
          ),
        ),
        SpaceThemesState.loading => _box(ThemeStillTiles(columns: columns)),
        SpaceThemesState.loaded when gallery.space.isEmpty => _box(
          const ThemeEmptyTile(
            key: Key('theme-space-empty'),
            title: 'Nothing shared yet.',
            next: 'Share one of yours from its menu.',
          ),
        ),
        SpaceThemesState.loaded => ThemeTileRows(
          columns: columns,
          children: [for (final e in gallery.space) tile(e)],
        ),
      },
    ];
  }
}

/// Back while a theme is tried only ends that, and the page stays.
class _TrialGuard implements SettingsLeaveGuard {
  const _TrialGuard(this._trial);

  final ThemeTrialController _trial;

  @override
  bool get blocking => true;

  @override
  Future<bool> confirmLeave() async {
    _trial.end();
    return false;
  }
}

/// Clips the page at its top and bottom only, so the ring round a tile at
/// either side stays whole.
class _RingRoom extends CustomClipper<Rect> {
  const _RingRoom();

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(-AppSpacing.s8, 0, size.width + AppSpacing.s8, size.height);

  @override
  bool shouldReclip(_RingRoom oldClipper) => false;
}
