// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Theme tiles in even rows, each as tall as its tallest tile, and the still
/// ones that hold their place while the Space's themes load.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'theme_preview.dart' show kThemePreviewAspect;

/// Content this wide shows three themes across, less shows two.
const kThemeWideFrom = 520.0;

const _gap = AppSpacing.s16;

/// Built lazily by row: a Space's pictures load as they come into view.
class ThemeTileRows extends StatelessWidget {
  const ThemeTileRows({
    super.key,
    required this.columns,
    required this.children,
  });

  final int columns;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SliverList.separated(
    itemCount: (children.length / columns).ceil(),
    separatorBuilder: (_, _) => const SizedBox(height: _gap),
    itemBuilder: (_, row) => themeTileRow(
      children.sublist(
        row * columns,
        math.min(children.length, (row + 1) * columns),
      ),
      columns,
    ),
  );
}

/// One row of [columns], left empty where [tiles] run out.
Widget themeTileRow(List<Widget> tiles, int columns, {double gap = _gap}) =>
    Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: gap,
      children: [
        for (var i = 0; i < columns; i++)
          Expanded(
            child: i < tiles.length ? tiles[i] : const SizedBox.shrink(),
          ),
      ],
    );

/// Shown only once loading takes long enough to notice.
class ThemeStillTiles extends StatefulWidget {
  const ThemeStillTiles({super.key, required this.columns});

  final int columns;

  static const delay = Duration(milliseconds: 300);

  @override
  State<ThemeStillTiles> createState() => _ThemeStillTilesState();
}

class _ThemeStillTilesState extends State<ThemeStillTiles> {
  bool _shown = false;
  late final _timer = Timer(ThemeStillTiles.delay, () {
    if (mounted) setState(() => _shown = true);
  });

  @override
  void initState() {
    super.initState();
    _timer;
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final tile = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppSpacing.s8,
      children: [
        AspectRatio(
          aspectRatio: kThemePreviewAspect,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: tokens.surfaceSunken,
              border: Border.all(color: tokens.borderSubtle),
              borderRadius: BorderRadius.circular(AppRadii.card),
            ),
          ),
        ),
        const Text('', style: AppText.ui),
      ],
    );
    return Semantics(
      label: 'Loading themes',
      child: Opacity(
        opacity: _shown ? 1 : 0,
        child: themeTileRow(
          [for (var i = 0; i < 3; i++) tile].take(widget.columns).toList(),
          widget.columns,
        ),
      ),
    );
  }
}
