// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// DRAFT for the design review: Appearance and Themes drawn from sample data
/// alone. Goes away once the pages are built on the real providers.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/theme_look.dart';
import 'settings_control_column.dart';
import 'settings_detail_row.dart';
import 'settings_section_header.dart';
import 'settings_segmented_row.dart';
import 'settings_select_row.dart';
import 'settings_slider_row.dart';
import 'settings_sub_pages.dart';
import 'settings_toggle_row.dart';
import 'theme_gallery_frame.dart';
import 'theme_preview.dart';
import 'theme_stage.dart';
import 'theme_tile.dart';

class ThemeDraftData {
  const ThemeDraftData({
    required this.current,
    required this.quick,
    required this.official,
    required this.builtIn,
    required this.yours,
    required this.space,
    this.follow = false,
    this.light,
    this.dark,
  });

  final ThemeLook current;
  final List<ThemeLook> quick;
  final List<ThemeLook> official;
  final List<ThemeLook> builtIn;
  final List<ThemeLook> yours;
  final List<ThemeLook> space;
  final bool follow;
  final ThemeLook? light;
  final ThemeLook? dark;
}

final themeScreensDraftProvider = Provider<ThemeDraftData?>((ref) => null);

void _nothing() {}

class AppearanceDraft extends StatelessWidget {
  const AppearanceDraft({super.key, required this.data});

  final ThemeDraftData data;

  @override
  Widget build(BuildContext context) => SettingsControlColumn(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [_theme(), _lightAndDark(context), _text()],
    ),
  );

  Widget _theme() => LayoutBuilder(
    builder: (context, box) {
      final wide = SettingsControlColumn.besideAt(box.maxWidth);
      return SettingsSectionCard(
        topGap: AppSpacing.s12,
        children: [
          ThemeStage(look: data.current),
          _identity(context, wide: wide),
          _quick(wide ? 5 : 4),
          SettingsDetailRow(
            title: 'Picture and colours',
            detail: 'Make your own version of this theme.',
            trailing: _chevron(context),
            onTap: _nothing,
          ),
        ],
      );
    },
  );

  Widget _chevron(BuildContext context) => Icon(
    AppIcons.chevronRight,
    size: AppSizes.icon16,
    color: Theme.of(context).extension<AppTokens>()!.textSecondary,
  );

  Widget _identity(BuildContext context, {required bool wide}) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          data.current.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppText.heading.copyWith(
            color: tokens.textPrimary,
            fontWeight: AppWeights.semi,
          ),
        ),
        Text(
          'by ${data.current.author}',
          style: AppText.caption.copyWith(color: tokens.textSecondary),
        ),
      ],
    );
    final change = AppButton(
      label: 'Change theme',
      variant: AppButtonVariant.primary,
      full: !wide,
      touch: wide ? null : true,
      onPressed: _nothing,
    );
    return SettingsCardBlock(
      gap: AppSpacing.s12,
      children: wide
          ? [
              Row(
                children: [
                  Expanded(child: text),
                  change,
                ],
              ),
            ]
          : [text, change],
    );
  }

  Widget _quick(int columns) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.s16,
      AppSpacing.s16,
      AppSpacing.s16,
      AppSpacing.s12,
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: AppSpacing.s12,
      children: [
        for (final look in data.quick.take(columns))
          Expanded(
            child: ThemeQuickTile(
              look: look,
              inUse: look.id == data.current.id,
              onTap: _nothing,
            ),
          ),
      ],
    ),
  );

  Widget _lightAndDark(BuildContext context) => SettingsSectionCard(
    title: 'Light and dark',
    children: [
      SettingsToggleRow(
        label: 'Match this device',
        description: 'One theme by day, another by night.',
        value: data.follow,
        semanticLabel: 'Match this device',
        onChanged: (_) {},
      ),
      if (data.follow) ...[
        _slot(context, 'Light', data.light!),
        _slot(context, 'Dark', data.dark!),
      ],
      SettingsToggleRow(
        label: 'High contrast',
        description: 'Stronger text and borders, no picture.',
        value: false,
        semanticLabel: 'High contrast',
        onChanged: (_) {},
      ),
    ],
  );

  Widget _slot(BuildContext context, String when, ThemeLook look) =>
      SettingsDetailRow(
        leading: SizedBox(
          width: 64,
          child: ThemeFrame(
            ringed: false,
            radius: AppRadii.control,
            child: ThemePreview(look: look),
          ),
        ),
        title: look.name,
        detail: when,
        trailing: _chevron(context),
        onTap: _nothing,
      );

  Widget _text() => SettingsSectionCard(
    title: 'Text and density',
    children: [
      SettingsSliderRow(
        label: 'Interface size',
        valueLabel: '100%',
        value: 100,
        min: 80,
        max: 130,
        minLabel: '80%',
        maxLabel: '130%',
        divisions: 10,
        onChanged: (_) {},
      ),
      SettingsSegmentedRow<AppDensity>(
        label: 'Message density',
        value: AppDensity.normal,
        choices: const [
          SettingsChoice(value: AppDensity.compact, label: 'Compact'),
          SettingsChoice(value: AppDensity.normal, label: 'Default'),
          SettingsChoice(value: AppDensity.spacious, label: 'Spacious'),
        ],
        onChanged: (_) {},
      ),
      Builder(
        builder: (context) => SettingsDetailRow(
          title: 'More display options',
          detail: 'Clock, motion, thread lines and reactions.',
          trailing: _chevron(context),
          onTap: _nothing,
        ),
      ),
    ],
  );
}

/// From this content width three tiles stand side by side.
const _threeAcross = 720.0;

/// The narrowest a swatch gets at text size 100%.
const _swatchLeast = 66.0;

class ThemesDraft extends StatelessWidget {
  const ThemesDraft({super.key, required this.data});

  final ThemeDraftData data;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final columns = box.maxWidth >= _threeAcross ? 3 : 2;
      final touch = AppTouchTargets.of(context);
      final size = touch ? AppButtonSize.md : AppButtonSize.sm;
      return ListView(
        key: const Key('themes-draft-list'),
        // Room for the ring around a tile at the edge.
        padding: EdgeInsets.only(
          left: 4,
          right: 4,
          bottom: SettingsSubPages.bottomInsetOf(context) + AppSpacing.s16,
        ),
        children: [
          const _Heading('Made by slim-m', first: true),
          _grid(data.official, columns, touch),
          const _Heading('Built in'),
          _swatches(_swatchColumns(context, box.maxWidth)),
          _Heading(
            'Yours',
            actions: [
              AppButton(
                label: 'Open a file',
                variant: AppButtonVariant.ghost,
                size: size,
                onPressed: _nothing,
              ),
              AppButton(
                label: 'New',
                icon: AppIcons.add,
                size: size,
                onPressed: _nothing,
              ),
            ],
          ),
          _grid(data.yours, columns, touch),
          const _Heading('From this Space'),
          _grid(data.space, columns, touch),
        ],
      );
    },
  );

  Widget _grid(List<ThemeLook> looks, int columns, bool touch) => _Rows(
    columns: columns,
    gap: columns == 2 && !touch ? AppSpacing.s20 : AppSpacing.s16,
    children: [
      for (final look in looks)
        ThemeTile(
          look: look,
          inUse: look.id == data.current.id,
          onTap: _nothing,
          trailing: ThemeCardButton(
            icon: AppIcons.moreVertical,
            label: 'More for ${look.name}',
            tooltip: 'More',
            onPressed: _nothing,
          ),
        ),
    ],
  );

  /// As many as leave the longest built-in name whole at this text size.
  int _swatchColumns(BuildContext context, double width) {
    final least = MediaQuery.textScalerOf(context).scale(_swatchLeast);
    return ((width + AppSpacing.s12) / (least + AppSpacing.s12)).floor().clamp(
      2,
      data.builtIn.length,
    );
  }

  Widget _swatches(int columns) => _Rows(
    columns: columns,
    gap: AppSpacing.s12,
    children: [
      for (final look in data.builtIn)
        ThemeSwatch(
          look: look,
          inUse: look.id == data.current.id,
          onTap: _nothing,
        ),
    ],
  );
}

/// Equal columns whose rows are as tall as their tallest tile.
class _Rows extends StatelessWidget {
  const _Rows({
    required this.columns,
    required this.gap,
    required this.children,
  });

  final int columns;
  final double gap;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    spacing: gap,
    children: [
      for (var row = 0; row < children.length; row += columns)
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: gap,
          children: [
            for (var i = row; i < row + columns; i++)
              Expanded(
                child: i < children.length ? children[i] : const SizedBox(),
              ),
          ],
        ),
    ],
  );
}

class _Heading extends StatelessWidget {
  const _Heading(this.title, {this.first = false, this.actions = const []});

  final String title;
  final bool first;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.center,
    spacing: AppSpacing.s8,
    children: [
      Expanded(
        child: SettingsSectionHeader(
          title,
          topGap: first ? AppSpacing.s12 : AppSpacing.s40,
        ),
      ),
      for (final action in actions)
        Padding(
          // The heading's own insets, so the button centres on its words.
          padding: const EdgeInsets.only(
            top: AppSpacing.s40 - 10,
            bottom: AppSpacing.s8,
          ),
          child: action,
        ),
    ],
  );
}
