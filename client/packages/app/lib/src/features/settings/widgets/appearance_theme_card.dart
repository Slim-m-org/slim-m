// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The first card of Appearance: light, dark or the device's choice, the theme
/// in use drawn large, a few others one tap away, and the way to all of them.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/display_preferences.dart';
import '../providers/resolved_theme.dart';
import '../providers/theme_gallery.dart';
import '../providers/theme_gallery_actions.dart';
import '../providers/theme_pictures.dart';
import '../providers/theme_selection.dart';
import '../providers/theme_slot.dart';
import '../providers/theme_source.dart';
import 'settings_detail_row.dart';
import 'settings_search.dart';
import 'settings_section_header.dart';
import 'settings_segmented_row.dart';
import 'settings_select_row.dart' show SettingsChoice;
import 'settings_sub_pages.dart';
import 'theme_editor_page.dart';
import 'theme_preview.dart';
import 'theme_quick_row.dart';
import 'theme_stage.dart';
import 'theme_tile.dart' show spaceDefaultLine;
import 'themes_page.dart';

class AppearanceThemeCard extends ConsumerStatefulWidget {
  const AppearanceThemeCard({super.key});

  static const stageKey = Key('appearance-theme-stage');
  static const allKey = Key('appearance-all-themes');
  static const makeKey = Key('appearance-make-theme');
  static const lightKey = Key('appearance-light-theme');
  static const darkKey = Key('appearance-dark-theme');

  @override
  ConsumerState<AppearanceThemeCard> createState() =>
      _AppearanceThemeCardState();
}

class _AppearanceThemeCardState extends ConsumerState<AppearanceThemeCard> {
  late final _actions = ThemeGalleryActions(
    ProviderScope.containerOf(context, listen: false),
  );

  /// A failure left over from the Themes page belongs to that page, not here.
  ThemeGalleryError? _inherited;

  @override
  void initState() {
    super.initState();
    _inherited = ref.read(themeGalleryStatusProvider).error;
  }

  void _open(SettingsSubPage page) => SettingsSubPages.of(context).push(page);

  @override
  Widget build(BuildContext context) {
    final worn = ref.watch(chosenThemeProvider);
    final gallery = ref.watch(themeGalleryProvider);
    final status = ref.watch(themeGalleryStatusProvider);
    ref.listen(themeGalleryStatusProvider, (_, next) {
      if (!SettingsSubPages.of(context).isEmpty) _inherited = next.error;
    });
    final showing = worn.showing(Theme.of(context).brightness);
    final entry = gallery.entryOf(showing);
    return SettingsSectionCard(
      children: [
        SettingsSegmentedRow<ThemeMode>(
          label: 'Mode',
          value: worn.mode,
          choices: const [
            SettingsChoice(value: ThemeMode.light, label: 'Light'),
            SettingsChoice(value: ThemeMode.dark, label: 'Dark'),
            SettingsChoice(value: ThemeMode.system, label: 'System'),
          ],
          onChanged: (mode) => unawaited(
            ref.read(themeSelectionProvider.notifier).setMode(mode),
          ),
        ),
        _Stage(slot: showing),
        _Name(
          slot: showing,
          line: worn.followed != null
              ? spaceDefaultLine(gallery.spaceDefault?.author)
              : _source(showing, entry),
          onSave: entry?.kind == ThemeKind.unsaved && !status.busy
              ? () => unawaited(_actions.keep(showing))
              : null,
          unsaved: entry?.kind == ThemeKind.unsaved,
        ),
        if (status.error case final error? when error != _inherited)
          Padding(
            padding: const EdgeInsets.all(AppSpacing.s16),
            child: AppErrorState(
              key: const Key('appearance-theme-error'),
              message: error.message,
              detail: error.detail,
              onDismiss: ref.read(themeGalleryStatusProvider.notifier).dismiss,
            ),
          ),
        ThemeQuickRow(
          worn: showing,
          enabled: !status.busy,
          onUse: (slot) =>
              unawaited(_actions.use(slot, Theme.of(context).brightness)),
        ),
        if (worn.mode == ThemeMode.system)
          for (final kind in const [Brightness.light, Brightness.dark])
            _slotRow(kind, worn.slot(kind)),
        SettingsDetailRow(
          key: AppearanceThemeCard.allKey,
          title: 'All themes',
          detail: 'Made by slim-m, by you and by this Space.',
          trailing: const _Chevron(),
          onTap: () => _open(themesSubPage()),
        ),
        _editRow(showing, entry),
      ],
    );
  }

  Widget _editRow(ThemeSlot slot, ThemeEntry? entry) {
    const make = 'Make your own';
    final own = entry?.kind == ThemeKind.mine;
    final row = SettingsDetailRow(
      key: AppearanceThemeCard.makeKey,
      title: own ? 'Edit ${slot.name}' : make,
      detail: own
          ? 'Change its picture and colours.'
          : 'Start from ${slot.name}. Add your own picture and colours.',
      trailing: const _Chevron(),
      onTap: () => _open(themeEditorSubPage(wornEditorSeed(slot, entry))),
    );
    // Search finds the row under the one name it has in the index.
    return own ? SettingsHighlightTarget(label: make, child: row) : row;
  }

  String? _source(ThemeSlot slot, ThemeEntry? entry) => switch (entry?.kind) {
    null when slot.source is BuiltInThemeSource => 'by slim-m',
    ThemeKind.official || ThemeKind.plain => 'by slim-m',
    ThemeKind.mine => 'by you',
    ThemeKind.space =>
      entry!.author == null ? 'from this Space' : 'by ${entry.author}',
    ThemeKind.unsaved || null => null,
  };

  Widget _slotRow(Brightness kind, ThemeSlot slot) => SettingsDetailRow(
    key: kind == Brightness.light
        ? AppearanceThemeCard.lightKey
        : AppearanceThemeCard.darkKey,
    title: slot.name,
    detail: 'When this device is ${kind.name}',
    leading: ThemeThumb.of(slot, width: 64),
    trailing: const _Chevron(),
    onTapSemanticLabel: '${slot.name}, when this device is ${kind.name}',
    onTap: () => _open(themesSubPage(kind)),
  );
}

class _Chevron extends StatelessWidget {
  const _Chevron();

  @override
  Widget build(BuildContext context) => Icon(
    AppIcons.chevronRight,
    size: AppSizes.icon16,
    color: Theme.of(context).extension<AppTokens>()!.textSecondary,
  );
}

/// The theme as the app shows it now, high contrast included.
class _Stage extends ConsumerWidget {
  const _Stage({required this.slot});

  final ThemeSlot slot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final plain =
        ref.watch(highContrastControllerProvider) ||
        MediaQuery.highContrastOf(context);
    final picture = plain ? null : slot.picture;
    return ThemeStage(
      key: AppearanceThemeCard.stageKey,
      tokens: plain ? applyHighContrast(slot.tokens) : slot.tokens,
      picture: picture == null
          ? null
          : ref.watch(themePictureProvider(picture)).valueOrNull,
      treatment: slot.treatment,
    );
  }
}

class _Name extends StatelessWidget {
  const _Name({
    required this.slot,
    required this.line,
    required this.unsaved,
    required this.onSave,
  });

  final ThemeSlot slot;

  /// Who made it, or that the Space chose it.
  final String? line;

  /// Nothing on this device or in the Space holds it any more.
  final bool unsaved;
  final VoidCallback? onSave;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s16,
        vertical: AppSpacing.s12,
      ),
      child: Row(
        spacing: AppSpacing.s12,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                Text(
                  slot.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.ui.copyWith(
                    color: tokens.textPrimary,
                    fontWeight: AppWeights.semi,
                  ),
                ),
                if (unsaved)
                  const AppBadge(
                    variant: AppBadgeVariant.warn,
                    label: 'Not saved',
                  )
                else if (line case final line?)
                  Text(
                    line,
                    style: AppText.caption.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
          if (unsaved)
            AppButton(
              key: const Key('appearance-save-theme'),
              label: 'Save',
              semanticLabel: 'Save ${slot.name}',
              disabled: onSave == null,
              onPressed: onSave,
            ),
        ],
      ),
    );
  }
}
