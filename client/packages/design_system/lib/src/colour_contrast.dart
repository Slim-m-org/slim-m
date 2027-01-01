// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Colour math for colours people choose themselves: how far one reads
/// against another, and the smallest change that makes it read.
library;

import 'dart:math' as math;

import 'package:flutter/painting.dart';

/// The WCAG contrast ratio of [a] against [b], from 1 to 21.
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = math.max(la, lb);
  final lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

/// [color] with its lightness moved just far enough from [surface] to reach
/// [minRatio], keeping its hue and saturation; unchanged when it already does.
/// Goes lighter on a dark surface and darker on a light one, and on one in
/// between that not even white reads on, darker.
Color nudgeForContrast(Color color, Color surface, {double minRatio = 3}) {
  final hsl = HSLColor.fromColor(color);
  return _untilItReads(
    color,
    [surface],
    minRatio,
    (goal, share) => hsl
        .withLightness(hsl.lightness + (goal - hsl.lightness) * share)
        .toColor()
        .withValues(alpha: color.a),
  );
}

/// [color] mixed with as much black or white as [minRatio] takes on all of
/// [surfaces]; unchanged when it already reaches it. Unlike with
/// [nudgeForContrast] a pale colour stays pale, so that it never ends as the
/// vivid one of its hue.
Color mixForContrast(
  Color color,
  List<Color> surfaces, {
  double minRatio = 3,
}) =>
    _untilItReads(
      color,
      surfaces,
      minRatio,
      // As a screen gets it, so a rounding step never falls short.
      (goal, share) => Color(
        Color.lerp(
          color,
          Color.from(alpha: color.a, red: goal, green: goal, blue: goal),
          share,
        )!
            .toARGB32(),
      ),
    );

/// The least share of the way [towards] white, 1, or black, 0, that makes
/// [color] read on all of [surfaces].
Color _untilItReads(
  Color color,
  List<Color> surfaces,
  double minRatio,
  Color Function(double goal, double share) towards,
) {
  bool reads(Color shown) =>
      surfaces.every((surface) => contrastRatio(shown, surface) >= minRatio);
  if (reads(color)) return color;
  final isTowardWhite = reads(const Color(0xFFFFFFFF)) &&
      surfaces.every((surface) => surface.computeLuminance() < 0.5);
  final goal = isTowardWhite ? 1.0 : 0.0;
  var lo = 0.0;
  var hi = 1.0;
  for (var i = 0; i < 24; i++) {
    final mid = (lo + hi) / 2;
    if (reads(towards(goal, mid))) {
      hi = mid;
    } else {
      lo = mid;
    }
  }
  return towards(goal, hi);
}

/// The most [tint] that can be laid over [base] while [text] still reads on it
/// at [minRatio]. Works on the colours a screen gets, so a rounding step never
/// falls short of the ratio.
Color tintUnderText({
  required Color base,
  required Color tint,
  required Color text,
  double minRatio = 4.5,
}) {
  Color at(double share) => Color(Color.lerp(base, tint, share)!.toARGB32());
  bool reads(double share) => contrastRatio(text, at(share)) >= minRatio;
  if (reads(1)) return tint;
  var lo = 0.0;
  var hi = 1.0;
  for (var i = 0; i < 16; i++) {
    final mid = (lo + hi) / 2;
    if (reads(mid)) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return at(lo);
}

/// The index of the colour in [palette] that looks closest to [color],
/// compared in CIELAB so the match follows the eye rather than raw RGB.
int nearestColourIndex(Color color, List<Color> palette) {
  final target = _lab(color);
  var best = 0;
  var bestDistance = double.infinity;
  for (var i = 0; i < palette.length; i++) {
    final lab = _lab(palette[i]);
    final d = math.pow(lab.$1 - target.$1, 2) +
        math.pow(lab.$2 - target.$2, 2) +
        math.pow(lab.$3 - target.$3, 2);
    if (d < bestDistance) {
      bestDistance = d.toDouble();
      best = i;
    }
  }
  return best;
}

(double, double, double) _lab(Color c) {
  double linear(double v) =>
      v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  final r = linear(c.r), g = linear(c.g), b = linear(c.b);
  final x = (r * 0.4124 + g * 0.3576 + b * 0.1805) / 0.95047;
  final y = r * 0.2126 + g * 0.7152 + b * 0.0722;
  final z = (r * 0.0193 + g * 0.1192 + b * 0.9505) / 1.08883;
  double f(double t) =>
      t > 0.008856 ? math.pow(t, 1 / 3).toDouble() : 7.787 * t + 16 / 116;
  return (116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z)));
}
