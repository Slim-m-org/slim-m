// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space-wide photo compression controls on the retention and limits pane:
/// whether uploads are shrunk, which file types, whether the original is kept,
/// and, always, what happens to their metadata.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../widgets/optimistic_setting_state.dart';
import '../../../../widgets/run_guarded.dart';
import '../../widgets/settings_draft_guard.dart';
import '../../widgets/settings_save_feedback.dart';
import '../../widgets/settings_search.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_segmented_row.dart';
import '../../widgets/settings_select_row.dart';
import '../../widgets/settings_toggle_row.dart';
import '../../../../widgets/load_error_block.dart';

const _metadataChoices = <SettingsChoice<String>>[
  SettingsChoice(value: 'keep', label: 'Keep all'),
  SettingsChoice(value: 'remove_location', label: 'No location'),
  SettingsChoice(value: 'remove_all', label: 'None'),
];

/// The extensions typed into the field, in order, without blanks.
List<String> parseExtensions(String text) => [
  for (final part in text.split(RegExp(r'[\s,;]+')))
    if (part.isNotEmpty) part,
];

class MediaCompressionSection extends ConsumerStatefulWidget {
  const MediaCompressionSection({super.key});

  @override
  ConsumerState<MediaCompressionSection> createState() =>
      _MediaCompressionSectionState();
}

class _MediaCompressionSectionState
    extends ConsumerState<MediaCompressionSection>
    with
        GuardedActionState<MediaCompressionSection>,
        OptimisticSettingState<
          MediaCompressionSection,
          api.SpaceMediaCompression
        > {
  final _types = TextEditingController();
  bool _seeded = false;

  @override
  void dispose() {
    _types.dispose();
    super.dispose();
  }

  bool _savingTypes = false;

  Future<void> _save(
    api.SpaceMediaCompression next, {
    bool? enabled,
    List<String>? extensions,
    String? metadata,
    bool? keepOriginal,
  }) {
    final hadPendingTypes = _typesDiffer(
      ref.read(spaceMediaCompressionProvider).valueOrNull ?? next,
    );
    return saveOptimistic(
      next,
      whatFailed: 'change photo compression',
      action: () async {
        final saved = await ref
            .read(apiProvider)
            .setSpaceMediaCompression(
              enabled: enabled,
              extensions: extensions,
              metadata: metadata,
              keepOriginal: keepOriginal,
            );
        if (mounted && (extensions != null || !hadPendingTypes)) {
          _types.text = saved.extensions.join(', ');
        }
      },
      refresh: spaceMediaCompressionProvider,
    );
  }

  bool _typesDiffer(api.SpaceMediaCompression current) {
    final typed = parseExtensions(_types.text.toLowerCase());
    return typed.join(',') != current.extensions.join(',');
  }

  @override
  Widget build(BuildContext context) {
    final setting = ref.watch(spaceMediaCompressionProvider);
    ref.listen(
      spaceMediaCompressionProvider,
      (_, next) => retireOptimistic(next),
    );
    final current = optimistic ?? setting.valueOrNull;
    if (current != null && !_seeded) {
      _seeded = true;
      _types.text = current.extensions.join(', ');
    }

    return ListenableBuilder(
      listenable: _types,
      builder: (context, child) => DraftLeaveScope(
        saving: _savingTypes,
        dirty: current != null && current.enabled && _typesDiffer(current),
        child: child!,
      ),
      child: _cards(setting, current),
    );
  }

  Widget _cards(
    AsyncValue<api.SpaceMediaCompression> setting,
    api.SpaceMediaCompression? current,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          title: 'Photo compression',
          children: [
            SettingsToggleRow(
              label: 'Compress photos',
              description: 'Large photos are resized and saved smaller.',
              value: current?.enabled ?? false,
              semanticLabel: 'Compress photos for the whole Space',
              onChanged: current == null || saving
                  ? null
                  : (on) => _save(current.copyWith(enabled: on), enabled: on),
            ),
            if (current != null && current.enabled) ..._options(current),
            if (setting.hasError && current == null)
              LoadErrorBlock(
                message: 'Could not load the current setting.',
                onRetry: () => ref.invalidate(spaceMediaCompressionProvider),
              ),
          ],
        ),
        if (current != null) _metadataCard(current),
        SettingsSaveFeedback(
          tick: successTick,
          error: actionError,
          onDismissError: clearActionError,
        ),
      ],
    );
  }

  List<Widget> _options(api.SpaceMediaCompression current) {
    return [
      _fileTypes(current),
      SettingsToggleRow(
        label: 'Keep originals',
        description: 'Also store each photo as sent, offered as a download.',
        value: current.keepOriginal,
        semanticLabel: 'Keep the original of compressed photos',
        onChanged: saving
            ? null
            : (keep) => _save(
                current.copyWith(keepOriginal: keep),
                keepOriginal: keep,
              ),
      ),
    ];
  }

  Widget _metadataCard(api.SpaceMediaCompression current) {
    return SettingsSectionCard(
      title: 'Photo privacy',
      children: [
        SettingsSegmentedRow<String>(
          label: 'Photo metadata',
          description: 'What is removed from uploaded photos.',
          value: current.metadata,
          choices: _metadataChoices,
          onChanged: (mode) => saving
              ? null
              : _save(current.copyWith(metadata: mode), metadata: mode),
        ),
      ],
    );
  }

  Widget _fileTypes(api.SpaceMediaCompression current) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final isDefault =
        current.extensions.join(',') == current.defaultExtensions.join(',');
    return SettingsHighlightTarget(
      label: 'File types',
      child: SettingsCardBlock(
        gap: AppSpacing.s8,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 2,
            children: [
              Text(
                'File types',
                style: AppText.ui.copyWith(color: tokens.textPrimary),
              ),
              Text(
                'Photo formats that get compressed.',
                style: AppText.caption.copyWith(color: tokens.textSecondary),
              ),
            ],
          ),
          ListenableBuilder(
            listenable: _types,
            builder: (context, _) => AppInput(
              controller: _types,
              mono: true,
              minLines: 1,
              maxLines: 3,
              placeholder: 'jpg, png, heic',
              semanticLabel: 'File types to compress',
              enabled: !saving,
              onSubmitted: (_) => _submitTypes(current),
            ),
          ),
          ListenableBuilder(
            listenable: _types,
            builder: (context, _) => Wrap(
              spacing: AppSpacing.s8,
              children: [
                if (_typesDiffer(current))
                  AppButton(
                    label: 'Save types',
                    variant: AppButtonVariant.primary,
                    size: AppButtonSize.sm,
                    disabled: saving,
                    onPressed: () => _submitTypes(current),
                  ),
                if (!isDefault)
                  AppButton(
                    label: 'Restore defaults',
                    variant: AppButtonVariant.ghost,
                    size: AppButtonSize.sm,
                    disabled: saving,
                    onPressed: () => _save(
                      current.copyWith(extensions: current.defaultExtensions),
                      extensions: const [],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _submitTypes(api.SpaceMediaCompression current) async {
    final typed = parseExtensions(_types.text);
    setState(() => _savingTypes = true);
    await _save(current.copyWith(extensions: typed), extensions: typed);
    if (mounted) setState(() => _savingTypes = false);
  }
}
