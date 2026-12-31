// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The soundboard's clips as small tiles, each with its emoji over its name.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../emoji/widgets/stored_emoji.dart';

/// Tiles in a popover row; a sheet fits as many as [_tileMinWidth] allows.
const _popoverColumns = 3;

const double _gap = AppSpacing.s4;

/// A tile's padding on every side, and the space between its emoji and name.
const double _inset = AppSpacing.s4;

/// Rows shown whole before the half row that says the list scrolls.
const _wholeRows = 5;

/// The narrowest tile a sheet gives a name, measured on a long starter one.
double _tileMinWidth(BuildContext context) {
  final name = TextPainter(
    text: TextSpan(
      text: 'wrong buzzer',
      style: DefaultTextStyle.of(context).style.merge(AppText.caption),
    ),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final width = name.width;
  name.dispose();
  return width.ceilToDouble() + _inset * 2;
}

/// Tiles in equal columns: three in the popover, and on a touch sheet as many
/// as fit a name like "wrong buzzer" whole. Each row is as tall as its longest
/// name, and past five rows half of the sixth shows that the list scrolls,
/// building only the rows near the ones in view.
class SoundboardClipGrid extends StatelessWidget {
  const SoundboardClipGrid({
    super.key,
    required this.clips,
    required this.shown,
    required this.scroll,
    required this.highlightFirst,
    required this.resting,
    required this.onPlay,
  });

  /// Every clip. They alone say how tall the grid is, so that it keeps its
  /// place while a search leaves fewer of them.
  final List<api.SoundClip> clips;

  /// Those of [clips] a search leaves, and all of them without one.
  final List<api.SoundClip> shown;

  final ScrollController scroll;

  /// Marks the clip that Enter in the search plays.
  final bool highlightFirst;

  final bool resting;

  final void Function(api.SoundClip clip) onPlay;

  int _columns(BuildContext context, double width) {
    if (!AppTouchTargets.of(context)) return _popoverColumns;
    final fit = (width + _gap) ~/ (_tileMinWidth(context) + _gap);
    return fit < 1 ? 1 : fit;
  }

  /// The height of [_wholeRows] rows and the top half of the next, or of all where there is none.
  double _peekHeight(
    BuildContext context,
    List<List<api.SoundClip>> rows,
    double tileWidth,
  ) {
    final style = DefaultTextStyle.of(context).style.merge(AppText.caption);
    final scaler = MediaQuery.textScalerOf(context);
    double rowHeight(List<api.SoundClip> row) {
      var name = 0.0;
      for (final clip in row) {
        final painter = TextPainter(
          text: TextSpan(text: clip.name, style: style),
          textAlign: TextAlign.center,
          textDirection: TextDirection.ltr,
          textScaler: scaler,
        )..layout(maxWidth: tileWidth - _inset * 2);
        if (painter.height > name) name = painter.height;
        painter.dispose();
      }
      return _inset * 3 + AppSizes.icon20 + name;
    }

    var height = 0.0;
    for (final row in rows.take(_wholeRows)) {
      height += rowHeight(row) + _gap;
    }
    if (rows.length <= _wholeRows) return height - _gap;
    return height + rowHeight(rows[_wholeRows]) / 2;
  }

  List<List<api.SoundClip>> _rows(List<api.SoundClip> clips, int columns) => [
    for (var i = 0; i < clips.length; i += columns)
      clips.sublist(i, (i + columns).clamp(0, clips.length)),
  ];

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = _columns(context, constraints.maxWidth);
        final width = (constraints.maxWidth - _gap * (columns - 1)) / columns;
        final all = _rows(clips, columns);
        if (all.length <= _wholeRows && identical(shown, clips)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: _gap,
            children: [for (final row in all) _row(row, width)],
          );
        }
        final rows = _rows(shown, columns);
        return SizedBox(
          height: _peekHeight(context, all, width),
          child: rows.isEmpty
              ? const _NoMatch()
              : ListView.separated(
                  controller: scroll,
                  padding: EdgeInsets.zero,
                  itemCount: rows.length,
                  separatorBuilder: (_, _) => const SizedBox(height: _gap),
                  itemBuilder: (_, i) => _row(
                    rows[i],
                    width,
                    marksFirst: highlightFirst && i == 0,
                  ),
                ),
        );
      },
    );
  }

  /// Every tile fills the row, so hover, press and focus cover the same height.
  Widget _row(
    List<api.SoundClip> row,
    double width, {
    bool marksFirst = false,
  }) => IntrinsicHeight(
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: _gap,
      children: [
        for (final (i, clip) in row.indexed)
          SizedBox(
            width: width,
            child: _ClipTile(
              key: ValueKey(clip.id),
              clip: clip,
              label: '${clip.name}, ${formatClipLength(clip.durationMs)}',
              highlighted: marksFirst && i == 0,
              resting: resting,
              onTap: () => onPlay(clip),
            ),
          ),
      ],
    ),
  );
}

class _NoMatch extends StatelessWidget {
  const _NoMatch();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Center(
      child: Text(
        'No matches.',
        style: AppText.body.copyWith(color: tokens.textSecondary),
      ),
    );
  }
}

/// One clip: its emoji, or the music icon for none, over its name. Hover,
/// press and keyboard focus draw as an emoji picker cell does.
class _ClipTile extends StatefulWidget {
  const _ClipTile({
    super.key,
    required this.clip,
    required this.label,
    required this.highlighted,
    required this.resting,
    required this.onTap,
  });

  final api.SoundClip clip;

  /// The clip's name and length, for a screen reader.
  final String label;

  final bool highlighted;

  /// Resting tiles look and read as disabled but keep their focus, so a
  /// keyboard user is not dropped after every play.
  final bool resting;

  final VoidCallback onTap;

  @override
  State<_ClipTile> createState() => _ClipTileState();
}

class _ClipTileState extends State<_ClipTile> {
  bool _hovered = false;
  bool _focused = false;
  bool _pressed = false;

  void _press(bool pressed) {
    if (_pressed != pressed) setState(() => _pressed = pressed);
  }

  Color _fill(AppTokens tokens) {
    if (widget.resting) return Colors.transparent;
    if (_pressed || widget.highlighted) return tokens.accentSoft;
    return _hovered ? tokens.surfaceSunken : Colors.transparent;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final enabled = !widget.resting;
    void activate() {
      if (enabled) widget.onTap();
    }

    final radius = BorderRadius.circular(AppRadii.control);
    final body = Container(
      padding: const EdgeInsets.all(_inset),
      decoration: BoxDecoration(color: _fill(tokens), borderRadius: radius),
      // In front, so that neither border takes room from the name.
      foregroundDecoration: BoxDecoration(
        border: _focused
            ? Border.all(color: tokens.focusRing, width: 2)
            : widget.highlighted
            ? Border.all(color: tokens.accentFill)
            : null,
        borderRadius: radius,
      ),
      child: Opacity(
        opacity: enabled ? 1 : 0.45,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: _inset,
          children: [
            StoredEmoji(widget.clip.emoji, placeholder: AppIcons.music),
            Text(
              widget.clip.name,
              textAlign: TextAlign.center,
              style: AppText.caption.copyWith(color: tokens.textPrimary),
            ),
          ],
        ),
      ),
    );
    return Semantics(
      label: widget.label,
      button: true,
      enabled: enabled,
      child: FocusableActionDetector(
        mouseCursor: enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onShowHoverHighlight: (v) => setState(() => _hovered = v),
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) => activate(),
          ),
        },
        child: GestureDetector(
          onTap: activate,
          onTapDown: enabled ? (_) => _press(true) : null,
          onTapUp: (_) => _press(false),
          onTapCancel: () => _press(false),
          child: ExcludeSemantics(child: body),
        ),
      ),
    );
  }
}
