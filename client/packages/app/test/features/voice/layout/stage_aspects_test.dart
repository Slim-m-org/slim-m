// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A share is laid out at its real aspect, steadied and clamped (decision 0114).
library;

import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/layout/stage_aspects.dart';
import 'package:slimm_app/src/features/voice/layout/stage_content.dart';
import 'package:slimm_app/src/features/voice/layout/stage_fit.dart';
import 'package:slimm_rtc/rtc.dart';

const _owner = Size(1688, 866);
const _gap = 12.0;

VoiceParticipant _sharer(String id) => VoiceParticipant(
  identity: id,
  name: id,
  isLocal: false,
  isSpeaking: false,
  isMuted: false,
  isScreenSharing: true,
  isCameraOn: false,
);

StageFit _fitWith(Map<String, double> aspects, {bool balanced = true}) {
  final shares = [
    _sharer('a'),
    _sharer('b'),
    _sharer('c'),
  ].where((s) => aspects.containsKey(shareItemId(s.identity))).toList();
  final content = buildStageContent(
    participants: shares,
    shares: shares,
    pinned: shares.first.identity,
    directPlaying: false,
    focusChosen: !balanced,
    aspectOf: (id) => aspects[id],
  );
  return fitStage(
    box: _owner,
    gap: _gap,
    content: content.items,
    people: content.people.length,
    balanced: balanced,
  );
}

double _ratio(Rect r) => r.width / r.height;
double _area(Rect r) => r.width * r.height;

void main() {
  group('steadyStageAspect', () {
    test('unknown or broken sizes fall back to 16:9', () {
      expect(steadyStageAspect(0), stageDefaultAspect);
      expect(steadyStageAspect(double.nan), stageDefaultAspect);
      expect(steadyStageAspect(double.infinity), stageDefaultAspect);
    });

    test('a near 16:9 frame snaps to 16:9', () {
      expect(steadyStageAspect(1.75), stageDefaultAspect);
      expect(steadyStageAspect(1.8), stageDefaultAspect);
    });

    test('extreme shapes are clamped', () {
      expect(steadyStageAspect(100), stageMaxAspect);
      expect(steadyStageAspect(0.1), stageMinAspect);
    });

    test('an ultrawide share keeps its exact shape', () {
      expect(steadyStageAspect(2560 / 1080), closeTo(2.370, 0.001));
      expect(steadyStageAspect(21 / 9), closeTo(2.333, 0.001));
    });
  });

  test('StageAspects only reports a change in the steadied value', () {
    final aspects = StageAspects();
    expect(aspects.report('share:a', 3.5), isTrue);
    expect(aspects.report('share:a', 3.52), isFalse);
    expect(aspects.report('share:a', 2.0), isTrue);
    expect(aspects['share:a'], 2.0);
    aspects.retainOnly(const []);
    expect(aspects['share:a'], isNull);
  });

  test('a share jittering around 2.35 stores one value', () {
    final aspects = StageAspects();
    var changes = 0;
    for (final f in [1.0, 1.01, 0.99, 1.008, 0.992, 1.01, 0.99]) {
      if (aspects.report('share:a', 2.35 * f)) changes++;
    }
    expect(changes, 1);
    expect(aspects.report('share:a', 2.37), isFalse);
    expect(aspects.report('share:a', 1.78), isTrue);
    expect(aspects['share:a'], stageDefaultAspect);
  });

  test('a lone 3.5:1 share is a 3.5:1 tile with no bars', () {
    final fit = _fitWith({shareItemId('a'): steadyStageAspect(3.5)});
    final r = fit.items[shareItemId('a')]!;
    expect(_ratio(r), closeTo(3.5, 0.02));
    expect(r.width, closeTo(_owner.width, 0.5));
  });

  test('an unreported share still lays out at 16:9', () {
    final fit = _fitWith({shareItemId('a'): stageDefaultAspect});
    expect(_ratio(fit.items[shareItemId('a')]!), closeTo(16 / 9, 0.01));
  });

  test('one 32:9 plus two 16:9 shares stay balanced and unclipped', () {
    final fit = _fitWith({
      shareItemId('a'): stageMaxAspect,
      shareItemId('b'): stageDefaultAspect,
      shareItemId('c'): stageDefaultAspect,
    });
    final rects = fit.items.values.toList();
    final big = rects.map(_area).reduce((a, b) => a > b ? a : b);
    for (final r in rects) {
      expect(_area(r), greaterThanOrEqualTo(big * 0.25 - 1e-6));
      expect(r.left, greaterThanOrEqualTo(0));
      expect(r.right, lessThanOrEqualTo(_owner.width + 0.5));
      expect(r.bottom, lessThanOrEqualTo(_owner.height + 0.5));
    }
    expect(_ratio(fit.items[shareItemId('a')]!), closeTo(32 / 9, 0.05));
  });

  test('a tall 9:16 window beside a 16:9 share is not cut off', () {
    final fit = _fitWith({
      shareItemId('a'): stageMinAspect,
      shareItemId('b'): stageDefaultAspect,
    });
    final tall = fit.items[shareItemId('a')]!;
    final wide = fit.items[shareItemId('b')]!;
    expect(_ratio(tall), closeTo(9 / 16, 0.02));
    expect(_area(tall), greaterThanOrEqualTo(_area(wide) * 0.25 - 1e-6));
    expect(tall.overlaps(wide), isFalse);
  });
}
