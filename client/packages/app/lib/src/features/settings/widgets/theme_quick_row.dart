// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A few themes one tap away: the one in use, the last used, and the slim-m
/// set to fill the row. The order holds still for as long as the page is open.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/official_themes.dart';
import '../providers/recent_themes.dart';
import '../providers/theme_gallery.dart';
import '../providers/theme_slot.dart';
import 'theme_tile.dart';
import 'theme_tile_rows.dart';

const _most = 5;

class ThemeQuickRow extends ConsumerStatefulWidget {
  const ThemeQuickRow({
    super.key,
    required this.worn,
    required this.enabled,
    required this.onUse,
  });

  final ThemeSlot worn;
  final bool enabled;
  final ValueChanged<ThemeSlot> onUse;

  @override
  ConsumerState<ThemeQuickRow> createState() => _ThemeQuickRowState();
}

class _ThemeQuickRowState extends ConsumerState<ThemeQuickRow> {
  /// The themes as first shown; what each looks like still follows the list.
  List<ThemeEntry>? _picked;

  List<ThemeEntry> _pick(ThemeGallery gallery) {
    final picked = <ThemeEntry>[];
    void add(ThemeEntry entry) {
      final slot = entry.slot;
      if (slot == null || picked.length == _most) return;
      if (!picked.any((e) => e.isWorn(slot) || entry.isWorn(e.slot!))) {
        picked.add(entry);
      }
    }

    final worn = widget.worn;
    add(
      gallery.entryOf(worn) ??
          ThemeEntry(kind: ThemeKind.plain, name: worn.name, slot: worn),
    );
    for (final recent in ref.read(recentThemesProvider)) {
      final entry = gallery.all
          .where((e) => e.slot?.source == recent.source)
          .firstOrNull;
      if (entry != null) add(entry);
    }
    gallery.official.forEach(add);
    gallery.plain.forEach(add);
    return picked;
  }

  @override
  Widget build(BuildContext context) {
    final gallery = ref.watch(themeGalleryProvider);
    final ready =
        !ref.watch(officialThemesProvider).isLoading &&
        gallery.spaceState != SpaceThemesState.loading;
    var picked = _picked;
    if (picked == null) {
      picked = _pick(gallery);
      if (ready) _picked = picked;
    }
    final shown = [
      for (final entry in picked) gallery.entryOf(entry.slot!) ?? entry,
    ];
    final actions = ThemeTileActions(
      enabled: widget.enabled,
      onUse: (entry) => widget.onUse(entry.slot!),
    );
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.s16),
      child: LayoutBuilder(
        builder: (context, box) {
          final columns = box.maxWidth >= 420 ? _most : 3;
          const gap = AppSpacing.s12;
          final width = (box.maxWidth - gap * (columns - 1)) / columns;
          final tiles = shown.take(columns).toList();
          final two = tiles.any((e) => _wraps(context, e.name, width));
          return themeTileRow(
            [
              for (final entry in tiles)
                ThemeQuickTile(
                  key: Key('quick-${entry.id}'),
                  entry: entry,
                  worn: entry.isWorn(widget.worn),
                  actions: actions,
                  reserveTwoLines: two,
                ),
            ],
            math.max(columns, tiles.length),
            gap: gap,
          );
        },
      ),
    );
  }

  bool _wraps(BuildContext context, String name, double width) {
    final painter = TextPainter(
      text: TextSpan(
        text: name,
        style: DefaultTextStyle.of(
          context,
        ).style.merge(ThemeQuickTile.nameStyle),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final wraps = painter.width > width;
    painter.dispose();
    return wraps;
  }
}
