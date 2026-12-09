// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Shares nobody focused are laid out balanced (decision 0114, amended 2026-12-09).
library;

import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/layout/stage_fit.dart';

const _gap = 12.0;
// The owner's stage: a share's aspect plus a thin rail's width, on a 1920x1080 window.
const _wide = Size(1682, 866);
const _short = Size(1540, 700);
const _phone = Size(390, 700);

List<StageItem> _shares(int n) => [
  for (var i = 0; i < n; i++) StageItem('s$i', StageKind.share, 16 / 9),
];

StageFit _fit(
  Size box,
  List<StageItem> content, {
  required bool balanced,
  int people = 0,
}) => fitStage(
  box: box,
  gap: _gap,
  content: content,
  people: people,
  balanced: balanced,
);

double _area(Rect r) => r.width * r.height;

void _expectBalanced(StageFit fit, Iterable<String> ids) {
  final areas = [for (final id in ids) _area(fit.items[id]!)];
  final big = areas.reduce((a, b) => a > b ? a : b);
  for (final a in areas) {
    expect(a, greaterThanOrEqualTo(big * 0.25 - 1e-6));
  }
}

void main() {
  test('three shares nobody focused fill the stage as a bento, not a rail', () {
    for (final box in [_wide, _short]) {
      final fit = _fit(box, _shares(3), balanced: true);
      _expectBalanced(fit, ['s0', 's1', 's2']);
      for (final r in fit.items.values) {
        expect(r.width, greaterThanOrEqualTo(400));
      }
      expect(fit.shape, isNot(StageShape.pinnedColumn));
    }
  });

  test('three shares with one focused still give it the room', () {
    final fit = _fit(_wide, _shares(3), balanced: false);
    final pinned = _area(fit.items['s0']!);
    expect(fit.shape, StageShape.pinnedColumn);
    for (final id in ['s1', 's2']) {
      expect(_area(fit.items[id]!), lessThan(pinned * 0.25));
    }
  });

  for (final box in [_wide, _short, _phone]) {
    test('two unfocused shares are the same size in $box', () {
      final fit = _fit(box, _shares(2), balanced: true);
      final a = _area(fit.items['s0']!);
      final b = _area(fit.items['s1']!);
      expect((a - b).abs() / a, lessThan(0.01));
    });
  }

  for (final n in [3, 4, 6]) {
    for (final box in [_wide, _short, _phone]) {
      test('$n unfocused shares keep the quarter rule in $box', () {
        final fit = _fit(box, _shares(n), balanced: true);
        _expectBalanced(fit, [for (var i = 0; i < n; i++) 's$i']);
        // ignore: avoid_print
        print('$n shares $box -> ${fit.shape}: ${fit.items.values.toList()}');
      });
    }
  }

  for (final box in const [Size(1688, 866), Size(1600, 866)]) {
    test('three unfocused shares at the owner box $box are balanced', () {
      final fit = _fit(box, _shares(3), balanced: true);
      _expectBalanced(fit, ['s0', 's1', 's2']);
      for (final r in fit.items.values) {
        expect(r.width, greaterThanOrEqualTo(400));
      }
    });
  }

  test('no stage width from 1200 to 1900 collapses an unfocused share', () {
    for (var w = 1200.0; w <= 1900; w += 20) {
      for (final n in [2, 3, 4, 5, 6]) {
        final fit = _fit(Size(w, 866), _shares(n), balanced: true);
        _expectBalanced(fit, [for (var i = 0; i < n; i++) 's$i']);
      }
    }
  });

  test('one share is laid out the same balanced or not', () {
    for (final box in [_wide, _short, _phone]) {
      final a = _fit(box, _shares(1), balanced: true);
      final b = _fit(box, _shares(1), balanced: false);
      expect(a.items['s0'], b.items['s0']);
    }
  });

  test('a mixed stage keeps shares balanced beside cameras and people', () {
    final content = [
      ..._shares(2),
      const StageItem('c0', StageKind.camera, 16 / 9),
      const StageItem('c1', StageKind.camera, 16 / 9),
    ];
    final fit = _fit(_wide, content, balanced: true, people: 2);
    _expectBalanced(fit, ['s0', 's1']);
    expect(fit.people, hasLength(2));
    for (final r in [...fit.items.values, ...fit.people]) {
      expect(
        Offset.zero & _wide,
        predicate<Rect>(
          (b) =>
              b.inflate(0.01).contains(r.topLeft) &&
              b.inflate(0.01).contains(r.bottomRight),
        ),
      );
    }
  });
}
