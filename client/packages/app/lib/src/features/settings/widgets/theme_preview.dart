// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A theme as a small picture of the app: the theme's own picture edge to
/// edge under a few pieces of interface, or, without one, a fuller
/// conversation in its colours, so both kinds weigh the same in one grid.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/theme_look.dart';

const kThemePreviewAspect = 16 / 10;

/// A picture stands for itself here, so it fades less than behind real text.
const _cardFade = 0.45;

class ThemePreview extends StatelessWidget {
  const ThemePreview({super.key, required this.look});

  final ThemeLook look;

  @override
  Widget build(BuildContext context) {
    final picture = look.picture;
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: AspectRatio(
          aspectRatio: kThemePreviewAspect,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: look.tokens.surfaceBase),
              if (picture != null) ...[
                Image(
                  image: picture,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
                ColoredBox(
                  color: look.tokens.surfaceBase.withValues(
                    alpha: look.dim * _cardFade,
                  ),
                ),
              ],
              CustomPaint(
                painter: _PreviewPainter(look.tokens, picture != null),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Every length is a share of the width, so a 70 px tile and a 280 px card
/// are the same picture.
class _PreviewPainter extends CustomPainter {
  const _PreviewPainter(this.t, this.overPicture);

  final AppTokens t;
  final bool overPicture;

  static const _list = 27.0;
  static const _selected = 1;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 100);
    final height = size.height / size.width * 100;
    _channels(canvas, height);
    if (overPicture) {
      _message(canvas, 29, name: 13, lines: const [38]);
      _message(canvas, 39, name: 10, lines: const [27], link: true, lit: true);
    } else {
      _message(canvas, 5, name: 13, lines: const [50, 34]);
      _message(
        canvas,
        18.5,
        name: 10,
        lines: const [27],
        link: true,
        lit: true,
      );
      _card(canvas, 27);
      _message(canvas, 40.5, name: 13, lines: const [42]);
    }
    _composer(canvas, height);
    canvas.restore();
  }

  Paint _fill(Color colour, [double opacity = 1]) =>
      Paint()..color = colour.withValues(alpha: colour.a * opacity);

  void _pill(Canvas canvas, Rect rect, Paint paint, [double? radius]) =>
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          rect,
          Radius.circular(radius ?? rect.height / 2),
        ),
        paint,
      );

  void _channels(Canvas canvas, double height) {
    canvas.drawRect(
      Rect.fromLTWH(0, 0, _list, height),
      _fill(t.surfaceSunken, overPicture ? 0.72 : 1),
    );
    if (!overPicture) {
      canvas.drawRect(
        Rect.fromLTWH(_list - 0.35, 0, 0.35, height),
        _fill(t.borderSubtle),
      );
    }
    _pill(canvas, const Rect.fromLTWH(4, 5.4, 12, 2.2), _fill(t.textPrimary));
    const widths = [9.0, 11.0, 8.0, 12.0];
    for (final (i, width) in widths.indexed) {
      final top = 12.0 + i * 7;
      final selected = i == _selected;
      if (selected) {
        _pill(
          canvas,
          Rect.fromLTWH(2, top, _list - 4, 6),
          _fill(t.accentSoft),
          1.6,
        );
        _pill(canvas, Rect.fromLTWH(2, top + 1.2, 0.8, 3.6), _fill(t.accent));
      }
      final ink = selected
          ? _fill(t.textPrimary)
          : _fill(t.textSecondary, 0.75);
      canvas.drawCircle(Offset(5.6, top + 3), 1.1, ink);
      _pill(canvas, Rect.fromLTWH(8.4, top + 2.1, width, 1.8), ink);
    }
  }

  void _message(
    Canvas canvas,
    double top, {
    required double name,
    required List<double> lines,
    bool link = false,
    bool lit = false,
  }) {
    canvas.drawCircle(
      Offset(_list + 7.2, top + 3.2),
      3.2,
      lit ? _fill(t.accentFill) : _fill(t.textSecondary, 0.7),
    );
    const left = _list + 13.0;
    _pill(
      canvas,
      Rect.fromLTWH(left, top + 0.4, name, 2),
      _fill(t.textPrimary),
    );
    for (final (i, width) in lines.indexed) {
      _pill(
        canvas,
        Rect.fromLTWH(left, top + 4.2 + i * 3.2, width, 1.8),
        link ? _fill(t.accent) : _fill(t.textSecondary, 0.85),
      );
    }
  }

  /// The link's card: the accent tint at a size that shows it.
  void _card(Canvas canvas, double top) {
    const left = _list + 13.0;
    final rect = Rect.fromLTWH(left, top, 40, 10);
    _pill(canvas, rect, _fill(t.accentSoft), 1.6);
    _pill(
      canvas,
      Rect.fromLTWH(left + 2, top + 2, 6, 6),
      _fill(t.accentFill),
      1.2,
    );
    _pill(
      canvas,
      Rect.fromLTWH(left + 10.5, top + 2.6, 20, 1.8),
      _fill(t.textPrimary),
    );
    _pill(
      canvas,
      Rect.fromLTWH(left + 10.5, top + 5.8, 14, 1.6),
      _fill(t.textSecondary, 0.85),
    );
  }

  void _composer(Canvas canvas, double height) {
    final box = Rect.fromLTRB(_list + 4, height - 12, 96, height - 4);
    _pill(canvas, box, _fill(t.surfaceRaised, overPicture ? 0.92 : 1), 2);
    if (!overPicture) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(box.deflate(0.2), const Radius.circular(2)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.4
          ..color = t.borderSubtle,
      );
    }
    _pill(
      canvas,
      Rect.fromLTWH(box.left + 3, box.center.dy - 0.9, 16, 1.8),
      _fill(t.textSecondary, 0.6),
    );
    _pill(
      canvas,
      Rect.fromLTWH(box.right - 6.4, box.center.dy - 2.5, 5, 5),
      _fill(t.accentFill),
      1.3,
    );
  }

  @override
  bool shouldRepaint(_PreviewPainter old) =>
      old.t != t || old.overPicture != overPicture;
}
