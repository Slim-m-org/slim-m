// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The theme in use, large: a stretch of a real channel with real text, over
/// its picture with the same fade and the same half-open panes the app uses.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/theme_look.dart';

/// Below this the channel list narrows and the stage gets shorter.
const _narrow = 480.0;

class ThemeStage extends StatelessWidget {
  const ThemeStage({super.key, required this.look});

  final ThemeLook look;

  @override
  Widget build(BuildContext context) {
    final picture = look.picture;
    final base = look.tokens.surfaceBase;
    return ExcludeSemantics(
      child: RepaintBoundary(
        // A picture of the app, not text to read: it keeps its proportions at every text size.
        child: MediaQuery.withNoTextScaling(
          child: LayoutBuilder(
            builder: (context, box) {
              final narrow = box.maxWidth < _narrow;
              return SizedBox(
                height: narrow ? 208 : 256,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ColoredBox(color: base),
                    if (picture != null) ...[
                      Image(
                        image: picture,
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      ),
                      ColoredBox(color: base.withValues(alpha: look.dim)),
                    ],
                    AppBackgroundScope(
                      paneAlpha: picture == null ? null : kBackgroundPaneAlpha,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _Channels(look.tokens, width: narrow ? 112 : 168),
                          Expanded(
                            child: _Chat(
                              look.tokens,
                              narrow: narrow,
                              full: picture == null,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _Channels extends StatelessWidget {
  const _Channels(this.tokens, {required this.width});

  final AppTokens tokens;
  final double width;

  static const _names = ['general', 'design', 'music'];

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    child: PaneSurface(
      color: tokens.surfaceSunken,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.s8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 2,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.s8,
                AppSpacing.s8,
                AppSpacing.s8,
                AppSpacing.s12,
              ),
              child: Text(
                'Friday crew',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.ui.copyWith(
                  color: tokens.textPrimary,
                  fontWeight: AppWeights.semi,
                ),
              ),
            ),
            for (final name in _names) _row(name, selected: name == _names[1]),
          ],
        ),
      ),
    ),
  );

  Widget _row(String name, {required bool selected}) {
    final ink = selected ? tokens.textPrimary : tokens.textSecondary;
    return Container(
      height: AppSizes.rowPointer,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s8),
      decoration: BoxDecoration(
        color: selected ? tokens.accentSoft : null,
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: Row(
        spacing: AppSpacing.s8,
        children: [
          Icon(
            AppIcons.hash,
            size: AppSizes.icon16,
            color: selected ? tokens.accent : ink,
          ),
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.ui.copyWith(color: ink),
            ),
          ),
        ],
      ),
    );
  }
}

class _Chat extends StatelessWidget {
  const _Chat(this.tokens, {required this.narrow, required this.full});

  final AppTokens tokens;
  final bool narrow;

  /// No picture to leave room for, so the conversation fills the pane.
  final bool full;

  @override
  Widget build(BuildContext context) => PaneSurface(
    color: tokens.surfaceBase,
    child: Padding(
      padding: EdgeInsets.all(narrow ? AppSpacing.s12 : AppSpacing.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: AppSpacing.s12,
        children: [
          Expanded(
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.bottomLeft,
                minHeight: 0,
                maxHeight: double.infinity,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  spacing: AppSpacing.s12,
                  children: [
                    if (full && !narrow)
                      _message('Mika', '9:38', 'Who is around tonight?'),
                    _message('Ada', '9:41', 'Photos from the trip are up.'),
                    _message(
                      'Grace',
                      '9:42',
                      narrow ? 'Love these.' : 'Love these. More here:',
                      link: narrow ? null : 'the album',
                      lit: true,
                    ),
                  ],
                ),
              ),
            ),
          ),
          _composer(),
        ],
      ),
    ),
  );

  Widget _message(
    String who,
    String time,
    String text, {
    String? link,
    bool lit = false,
  }) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: AppSpacing.s8,
    children: [
      Container(
        width: AppSizes.icon32,
        height: AppSizes.icon32,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: lit ? tokens.accentFill : tokens.borderStrong,
          shape: BoxShape.circle,
        ),
        child: Text(
          who[0],
          style: AppText.ui.copyWith(
            color: lit ? tokens.accentOn : tokens.surfaceBase,
            fontWeight: AppWeights.semi,
          ),
        ),
      ),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              spacing: AppSpacing.s8,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  who,
                  style: AppText.ui.copyWith(
                    color: tokens.textPrimary,
                    fontWeight: AppWeights.semi,
                  ),
                ),
                Text(
                  time,
                  style: AppText.micro.copyWith(color: tokens.textSecondary),
                ),
              ],
            ),
            Text.rich(
              TextSpan(
                text: text,
                children: [
                  if (link != null)
                    TextSpan(
                      text: ' $link',
                      style: TextStyle(color: tokens.accent),
                    ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.ui.copyWith(color: tokens.textPrimary),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _composer() => Container(
    height: 36,
    padding: const EdgeInsets.fromLTRB(AppSpacing.s12, 0, AppSpacing.s4, 0),
    decoration: BoxDecoration(
      color: tokens.surfaceRaised,
      border: Border.all(color: tokens.borderSubtle),
      borderRadius: BorderRadius.circular(AppRadii.control),
    ),
    child: Row(
      children: [
        Expanded(
          child: Text(
            'Message #design',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.ui.copyWith(color: tokens.textSecondary),
          ),
        ),
        Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            color: tokens.accentFill,
            borderRadius: BorderRadius.circular(AppRadii.control),
          ),
          child: Icon(
            AppIcons.send,
            size: AppSizes.icon16,
            color: tokens.accentOn,
          ),
        ),
      ],
    ),
  );
}
