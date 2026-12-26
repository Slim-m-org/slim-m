// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The editor's picture: choosing one, and how far it fades, blurs and
/// darkens towards its edges.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show LogTag, reportFailure;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/run_guarded.dart';
import '../../messages/widgets/attachment_picker.dart';
import '../providers/theme_draft.dart';
import '../providers/theme_pictures.dart';
import 'background_picture_menu.dart';
import 'settings_control_column.dart';
import 'settings_section_header.dart';
import 'settings_slider_row.dart';
import 'settings_toggle_row.dart';
import 'theme_editor_preview.dart';

class ThemePictureCard extends ConsumerStatefulWidget {
  const ThemePictureCard({super.key, required this.draft});

  /// Rebuild this card with it; it does not listen by itself.
  final ThemeDraft draft;

  static const rowKey = Key('theme-picture-row');
  static const fadeSliderKey = Key('theme-picture-fade');
  static const blurSliderKey = Key('theme-picture-blur');

  @override
  ConsumerState<ThemePictureCard> createState() => _ThemePictureCardState();
}

class _ThemePictureCardState extends ConsumerState<ThemePictureCard>
    with GuardedActionState<ThemePictureCard> {
  ThemeDraft get _draft => widget.draft;

  Future<void> _openMenu(BuildContext row) async {
    final action = await showBackgroundPictureMenu(
      row,
      canRemove: _draft.hasPicture,
    );
    if (action == null || !mounted) return;
    clearActionError();
    switch (action) {
      case BackgroundPictureAction.remove:
        _draft.removePicture();
      case BackgroundPictureAction.choose:
        await _pick(AttachmentSource.photoLibrary);
      case BackgroundPictureAction.browse:
        await _pick(AttachmentSource.stillImageFiles);
    }
  }

  Future<void> _pick(AttachmentSource source) async {
    final ThemePictureData? picture;
    try {
      final file = await ref.read(attachmentPickerProvider(source))();
      if (file == null) return;
      picture = await prepareThemePicture(await file.readAsBytes());
    } catch (e, stack) {
      reportFailure(LogTag.media, 'pick a theme picture', e, stack);
      if (mounted) setActionError('Could not open that photo.');
      return;
    }
    if (!mounted) return;
    if (picture == null) {
      setActionError('That picture could not be used. Try another.');
    } else {
      _draft.choosePicture(picture);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final has = _draft.hasPicture;
    return SettingsControlColumn(
      child: SettingsSectionCard(
        key: const Key('theme-editor-picture'),
        title: 'Picture',
        description: 'Behind the chat and the channel list.',
        children: [
          Builder(
            builder: (row) => AppListRow(
              key: ThemePictureCard.rowKey,
              label: has ? 'Change picture' : 'Add a picture',
              trailing: Icon(
                MediaQuery.sizeOf(context).width >= kCompactWidth
                    ? AppIcons.chevronDown
                    : AppIcons.chevronRight,
                size: AppSizes.icon16,
                color: tokens.textSecondary,
              ),
              onTap: () => unawaited(_openMenu(row)),
            ),
          ),
          if (actionError case final error?)
            Padding(
              padding: const EdgeInsets.all(AppSpacing.s16),
              child: AppErrorState(message: error, onDismiss: clearActionError),
            ),
          if (_draft.document.picture case final treatment? when has)
            ..._treatment(treatment),
        ],
      ),
    );
  }

  List<Widget> _treatment(ThemePicture treatment) {
    final range = watchDraftPicture(ref, _draft)?.range ?? PictureRange.worst;
    final colours = _draft.document.tokens;
    final floor = minimumBackgroundDim(colours, range);
    // On the slider's own 5% steps, so the lowest one still reads.
    final min = math.min((floor * 20).ceil() / 20, kBackgroundMaxDim);
    final fade = effectiveBackgroundDim(colours, treatment.dim, range);
    String percent(double v) => '${(v * 100).round()}%';
    return [
      if (min < kBackgroundMaxDim)
        SettingsSliderRow(
          sliderKey: ThemePictureCard.fadeSliderKey,
          label: 'Fade',
          valueLabel: percent(fade),
          value: fade.clamp(min, kBackgroundMaxDim),
          min: min,
          max: kBackgroundMaxDim,
          minLabel: percent(min),
          maxLabel: percent(kBackgroundMaxDim),
          divisions: math.max(1, ((kBackgroundMaxDim - min) / 0.05).round()),
          onChanged: (v) => _draft.treatPicture(treatment.copyWith(dim: v)),
        ),
      SettingsSliderRow(
        sliderKey: ThemePictureCard.blurSliderKey,
        label: 'Blur',
        valueLabel: percent(treatment.blur),
        value: treatment.blur,
        min: 0,
        max: 1,
        minLabel: '0%',
        maxLabel: '100%',
        divisions: 10,
        onChanged: (v) => _draft.treatPicture(treatment.copyWith(blur: v)),
      ),
      SettingsToggleRow(
        label: 'Vignette',
        description: 'Fades the edges.',
        value: treatment.vignette,
        semanticLabel: 'Vignette',
        onChanged: (v) => _draft.treatPicture(treatment.copyWith(vignette: v)),
      ),
    ];
  }
}
