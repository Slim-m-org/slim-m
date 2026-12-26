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

class ThemeEditorPreview extends StatelessWidget {
  const ThemeEditorPreview({
    super.key,
    required this.draft,
    required this.inset,
    required this.pinned,
  });

  final ThemeDraft draft;
  final double inset;

  /// Kept in view while the cards scroll; when false it scrolls away.
  final bool pinned;

  static const previewKey = Key('theme-editor-preview');

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final framed = DecoratedBox(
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
            child: ListenableBuilder(
              listenable: draft,
              builder: (_, _) => Consumer(
                builder: (_, ref, _) => ThemeStage(
                  key: previewKey,
                  tokens: draft.document.tokens,
                  picture: watchDraftPicture(ref, draft),
                  treatment: draft.document.picture,
                  tall: draft.hasPicture,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return pinned
        ? PinnedHeaderSliver(child: framed)
        : SliverToBoxAdapter(child: framed);
  }
}
