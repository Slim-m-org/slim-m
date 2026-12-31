// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The crop frame of a call tile picture promises what a narrow tile still
/// shows, so its limit is held against the tiles the stage really lays out.
library;

import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/layout/stage_fit.dart';
import 'package:slimm_app/src/features/voice/widgets/call_participant_tiles.dart';

const _share = StageItem('share', StageKind.share, 16 / 9);
const _other = StageItem('other', StageKind.share, 16 / 9);
const _camera = StageItem('camera', StageKind.camera, 16 / 9);

void main() {
  test('no person tile is narrower than the crop frame allows for', () {
    var narrowest = double.infinity;
    for (final box in const [
      Size(992, 632),
      Size(1256, 672),
      Size(1632, 912),
      Size(2400, 1300),
      Size(800, 600),
      Size(366, 640),
      Size(780, 300),
    ]) {
      for (final content in const [
        <StageItem>[],
        [_share],
        [_share, _other],
        [_camera],
        [_share, _camera],
      ]) {
        for (var people = 1; people <= 9; people++) {
          final fit = fitStage(
            box: box,
            gap: 12,
            content: content,
            people: people,
          );
          if (fit.peopleCollapsed) continue;
          for (final tile in fit.people) {
            narrowest = math.min(narrowest, tile.width / tile.height);
          }
        }
      }
    }
    expect(
      narrowest,
      moreOrLessEquals(kCallTileNarrowestAspect, epsilon: 0.01),
    );
  });
}
