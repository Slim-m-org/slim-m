// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The editor's picture: choosing one, how much of it shows in the chat and
/// the side panels, how far it fades towards new messages, blur and vignette.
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
import 'settings_disclosure.dart';
import 'settings_section_header.dart';
import 'settings_slider_row.dart';
import 'settings_toggle_row.dart';
import 'theme_editor_preview.dart';

class ThemePictureCard extends ConsumerStatefulWidget {
  const ThemePictureCard({super.key, required this.draft});

  /// Rebuild this card with it; it does not listen by itself.
  final ThemeDraft draft;

  static const rowKey = Key('theme-picture-row');
  static const chatSliderKey = Key('theme-picture-chat');
  static const panelSliderKey = Key('theme-picture-panels');
  static const fadeSliderKey = Key('theme-picture-fade');
  static const moreKey = Key('theme-picture-more');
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
        description: has
            ? 'How much of it shows.'
            : 'Behind the chat and the channel list.',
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
    return [
      _strength(
        ThemePictureCard.chatSliderKey,
        'Chat',
        treatment.dim,
        range,
        (dim) => treatment.copyWith(dim: dim),
      ),
      _strength(
        ThemePictureCard.panelSliderKey,
        'Side panels',
        treatment.panelDim ?? treatment.dim,
        range,
        (dim) => treatment.copyWith(panelDim: dim),
      ),
      _share(
        ThemePictureCard.fadeSliderKey,
        'Fade towards new messages',
        treatment.fade,
        (fade) => treatment.copyWith(fade: fade),
      ),
      SettingsDisclosure(
        title: 'More',
        summary: 'Blur, vignette',
        toggleKey: ThemePictureCard.moreKey,
        children: [
          _share(
            ThemePictureCard.blurSliderKey,
            'Blur',
            treatment.blur,
            (blur) => treatment.copyWith(blur: blur),
          ),
          SettingsToggleRow(
            label: 'Vignette',
            description: 'Fades the edges.',
            value: treatment.vignette,
            semanticLabel: 'Vignette',
            onChanged: (v) =>
                _draft.treatPicture(treatment.copyWith(vignette: v)),
          ),
        ],
      ),
    ];
  }

  static String _percent(double v) => '${(v * 100).round()}%';

  /// How much of the picture shows in one place, up to what keeps text there
  /// readable. The file keeps the opposite, how much of it is taken away.
  Widget _strength(
    Key key,
    String label,
    double dim,
    PictureRange range,
    ThemePicture Function(double dim) treated,
  ) {
    const min = 1 - kBackgroundMaxDim;
    final colours = _draft.document.tokens;
    // On the slider's own 5% steps, so the strongest one still reads.
    final max =
        ((1 - minimumBackgroundDim(colours, range)) * 20 + 1e-6)
            .floorToDouble() /
        20;
    if (max <= min) return const SizedBox.shrink();
    final shows = (1 - dim).clamp(min, max);
    return SettingsSliderRow(
      sliderKey: key,
      label: label,
      valueLabel: _percent(shows),
      value: shows,
      min: min,
      max: max,
      minLabel: _percent(min),
      maxLabel: _percent(max),
      keepEnds: true,
      divisions: math.max(1, ((max - min) * 20).round()),
      onChanged: (v) => _draft.treatPicture(treated(1 - v)),
    );
  }

  Widget _share(
    Key key,
    String label,
    double value,
    ThemePicture Function(double value) treated,
  ) => SettingsSliderRow(
    sliderKey: key,
    label: label,
    valueLabel: _percent(value),
    value: value,
    min: 0,
    max: 1,
    minLabel: '0%',
    maxLabel: '100%',
    keepEnds: true,
    divisions: 10,
    onChanged: (v) => _draft.treatPicture(treated(v)),
  );
}
