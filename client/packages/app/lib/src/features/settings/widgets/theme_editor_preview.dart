// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The editor's preview: the same stretch of conversation Appearance shows, in
/// the draft's colours, pinned over the cards where there is room.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/theme_draft.dart';
import '../providers/theme_pictures.dart';
import 'theme_stage.dart';

/// The picture [draft] holds, chosen here or kept already.
ThemePictureData? watchDraftPicture(WidgetRef ref, ThemeDraft draft) {
  final kept = draft.picture;
  return draft.chosenPicture ??
      (kept == null ? null : ref.watch(themePictureProvider(kept)).valueOrNull);
}

/// The cards keep this much height under a pinned preview.
const _cardsKeep = 200.0;

class ThemeEditorPreview extends StatelessWidget {
  const ThemeEditorPreview({
    super.key,
    required this.draft,
    required this.inset,
    required this.room,
  });

  final ThemeDraft draft;
  final double inset;

  /// The height the preview and the cards share. It stays in view while they
  /// scroll, tall with a picture, and scrolls away where there is too little.
  final double room;

  static const previewKey = Key('theme-editor-preview');

  bool _fits(double width, {required bool tall}) =>
      room - ThemeStage.heightFor(width, tall: tall) - 2 * AppSpacing.s12 >=
      _cardsKeep;

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
    builder: (context, box) => ListenableBuilder(
      listenable: draft,
      builder: (context, _) {
        final width = box.crossAxisExtent - 2 * inset;
        final tall = draft.hasPicture && _fits(width, tall: true);
        final framed = _framed(context, tall: tall);
        return _fits(width, tall: tall)
            ? PinnedHeaderSliver(child: framed)
            : SliverToBoxAdapter(child: framed);
      },
    ),
  );

  Widget _framed(BuildContext context, {required bool tall}) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.surfaceBase,
        border: Border(bottom: BorderSide(color: tokens.borderSubtle)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: inset,
          vertical: AppSpacing.s12,
        ),
        child: AppContentColumn(
          child: ThemeStageFrame(
            child: Consumer(
              builder: (_, ref, _) => ThemeStage(
                key: previewKey,
                tokens: draft.document.tokens,
                picture: watchDraftPicture(ref, draft),
                treatment: draft.document.picture,
                tall: tall,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
