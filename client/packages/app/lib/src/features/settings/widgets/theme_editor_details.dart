// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The editor's name, first on the page, and the two settings of the folded
/// rest: light or dark, and the theme its colours start from.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/theme_draft.dart';
import '../providers/theme_editor_sources.dart';
import 'settings_control_column.dart';
import 'settings_section_header.dart';
import 'settings_segmented_row.dart';
import 'settings_select_row.dart';
import 'theme_draft_select.dart';
import 'theme_preview.dart';

class ThemeEditorName extends StatelessWidget {
  const ThemeEditorName({super.key, required this.draft, required this.name});

  final ThemeDraft draft;
  final TextEditingController name;

  @override
  Widget build(BuildContext context) => ThemeDraftSelect(
    draft: draft,
    select: (d) => d.nameValid,
    builder: (context, valid) => SettingsSectionCard(
      topGap: 0,
      children: [
        _NameField(
          input: AppInput(
            key: const Key('theme-editor-name'),
            controller: name,
            semanticLabel: 'Theme name',
            counterMax: themeNameMaxChars,
            errorText: valid ? null : 'Use 1 to $themeNameMaxChars characters.',
            onChanged: draft.setName,
          ),
        ),
      ],
    ),
  );
}

class ThemeEditorBasis extends ConsumerWidget {
  const ThemeEditorBasis({
    super.key,
    required this.draft,
    required this.onStartFrom,
  });

  final ThemeDraft draft;

  /// Runs once a choice replaces the colours, so an open picker can close.
  final VoidCallback onStartFrom;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sources = ref.watch(themeEditorSourcesProvider);
    return ThemeDraftSelect(
      draft: draft,
      select: (d) => (
        brightness: d.document.brightness,
        startedFrom: d.startedFrom,
        base: d.document.base,
      ),
      builder: (context, shown) => SettingsControlColumn(
        child: SettingsSectionCard(
          children: [
            SettingsSegmentedRow<Brightness>(
              label: 'Light or dark',
              description: 'Which list it is in, and its system menus.',
              value: shown.brightness,
              choices: const [
                SettingsChoice(value: Brightness.light, label: 'Light'),
                SettingsChoice(value: Brightness.dark, label: 'Dark'),
              ],
              onChanged: draft.setBrightness,
            ),
            _startFrom(sources, shown.startedFrom, shown.base),
          ],
        ),
      ),
    );
  }

  Widget _startFrom(List<ThemeEditorSource> sources, String from, String base) {
    final known = sources.any((s) => s.key == from);
    return SettingsSelectRow<String>(
      key: const Key('theme-editor-start-from'),
      label: 'Start from',
      description: 'Replaces the colours, not the name or picture.',
      sheetTitle: 'Start from',
      value: known ? from : 'builtin:$base',
      choices: [
        for (final s in sources)
          SettingsChoice(
            value: s.key,
            label: s.label,
            leading: ThemeThumb(
              child: ThemePreviewDrawing(tokens: s.document.tokens),
            ),
          ),
      ],
      onChanged: (key) {
        final source = sources.firstWhere((s) => s.key == key);
        onStartFrom();
        draft.startFrom(source.document, key: source.key);
      },
    );
  }
}

/// The name and its field, the field's border on the card's inset.
class _NameField extends StatelessWidget {
  const _NameField({required this.input});

  final Widget input;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s16,
        vertical: AppSpacing.s16,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          Text(
            'Name',
            style: AppText.caption.copyWith(
              color: tokens.textPrimary,
              fontWeight: AppWeights.medium,
            ),
          ),
          input,
        ],
      ),
    );
  }
}
