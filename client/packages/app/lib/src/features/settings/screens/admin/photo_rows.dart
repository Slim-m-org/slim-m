// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the server does with uploaded photos: whether they are shrunk, which
/// formats, whether the original is kept, and which hidden details go. On the
/// Messages and files page and in the first-run admin setup.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../widgets/optimistic_setting_state.dart';
import '../../../../widgets/run_guarded.dart';
import '../../widgets/settings_disclosure.dart';
import '../../widgets/settings_draft_guard.dart';
import '../../widgets/settings_hairline.dart';
import '../../widgets/settings_save_bar.dart';
import '../../widgets/settings_save_feedback.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_segmented_row.dart';
import '../../widgets/settings_select_row.dart';
import '../../widgets/settings_toggle_row.dart';
import '../../../../widgets/load_error_block.dart';

const _metadataChoices = <SettingsChoice<String>>[
  SettingsChoice(value: 'keep', label: 'Nothing'),
  SettingsChoice(value: 'remove_location', label: 'Location'),
  SettingsChoice(value: 'remove_all', label: 'Everything'),
];

/// On the folded row, for a test or a snapshot to open it by.
const photoFormatsFoldKey = Key('photo-formats');

/// The extensions typed into the field, in order, without blanks.
List<String> parseExtensions(String text) => [
  for (final part in text.split(RegExp(r'[\s,;]+')))
    if (part.isNotEmpty) part,
];

class PhotoRows extends ConsumerStatefulWidget {
  const PhotoRows({super.key});

  @override
  ConsumerState<PhotoRows> createState() => _PhotoRowsState();
}

class _PhotoRowsState extends ConsumerState<PhotoRows>
    with
        GuardedActionState<PhotoRows>,
        OptimisticSettingState<PhotoRows, api.SpaceMediaCompression> {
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

    if (current == null) {
      return setting.hasError
          ? LoadErrorBlock(
              message: 'Could not load the photo settings.',
              onRetry: () => ref.invalidate(spaceMediaCompressionProvider),
            )
          : _compressRow(null);
    }
    return ListenableBuilder(
      listenable: _types,
      builder: (context, _) {
        final isDirty = current.enabled && _typesDiffer(current);
        return DraftLeaveScope(
          saving: _savingTypes,
          dirty: isDirty,
          child: _rows(current, isDirty: isDirty),
        );
      },
    );
  }

  Widget _rows(api.SpaceMediaCompression current, {required bool isDirty}) {
    return SettingsRowGroup(
      children: [
        _compressRow(current),
        if (current.enabled) ...[
          SettingsToggleRow(
            label: 'Keep originals',
            description: 'Also store each photo as sent, for download.',
            value: current.keepOriginal,
            semanticLabel: 'Keep originals',
            onChanged: saving
                ? null
                : (keep) => _save(
                    current.copyWith(keepOriginal: keep),
                    keepOriginal: keep,
                  ),
          ),
          _formats(current, isDirty: isDirty),
        ],
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SettingsSegmentedRow<String>(
              label: 'Remove from photos',
              description:
                  'Hidden details, such as where and when it was taken.',
              value: current.metadata,
              choices: _metadataChoices,
              onChanged: (mode) => saving
                  ? null
                  : _save(current.copyWith(metadata: mode), metadata: mode),
            ),
            SettingsSaveFeedback(
              tick: successTick,
              error: actionError,
              onDismissError: clearActionError,
              inCard: true,
            ),
          ],
        ),
      ],
    );
  }

  /// Null until the server has answered.
  Widget _compressRow(api.SpaceMediaCompression? current) => SettingsToggleRow(
    label: 'Compress photos',
    description: 'Large photos are resized and compressed.',
    value: current?.enabled ?? false,
    semanticLabel: 'Compress photos',
    onChanged: current == null || saving
        ? null
        : (on) => _save(current.copyWith(enabled: on), enabled: on),
  );

  /// The field folds away; the bar for an unsaved edit stays in sight.
  Widget _formats(api.SpaceMediaCompression current, {required bool isDirty}) {
    final isDefault =
        current.extensions.join(',') == current.defaultExtensions.join(',');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SettingsDisclosure(
          title: 'Photo formats',
          toggleKey: photoFormatsFoldKey,
          searchLabels: const {'Photo formats'},
          summary: current.extensions.join(', '),
          children: [
            SettingsCardBlock(
              gap: AppSpacing.s8,
              children: [
                AppInput(
                  controller: _types,
                  mono: true,
                  minLines: 1,
                  maxLines: 3,
                  placeholder: 'jpg, png, heic',
                  semanticLabel: 'Photo formats',
                  enabled: !saving,
                  onSubmitted: (_) => _submitTypes(current),
                ),
                if (!isDefault)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: AppButton(
                      label: 'Restore defaults',
                      variant: AppButtonVariant.ghost,
                      size: AppButtonSize.sm,
                      disabled: saving,
                      onPressed: () => _save(
                        current.copyWith(extensions: current.defaultExtensions),
                        extensions: const [],
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
        if (isDirty)
          SettingsSaveBar(
            docked: true,
            changeCount: 1,
            saving: saving,
            onDiscard: () => _types.text = current.extensions.join(', '),
            onSave: () => _submitTypes(current),
          ),
      ],
    );
  }

  Future<void> _submitTypes(api.SpaceMediaCompression current) async {
    final typed = parseExtensions(_types.text);
    setState(() => _savingTypes = true);
    await _save(current.copyWith(extensions: typed), extensions: typed);
    if (mounted) setState(() => _savingTypes = false);
  }
}
