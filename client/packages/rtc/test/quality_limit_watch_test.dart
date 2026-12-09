// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The start and end lines of a CPU or bandwidth limit on a sent layer.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/quality_limit_watch.dart';

final _t0 = DateTime(2026, 1, 1, 12);

DateTime _at(int seconds) => _t0.add(Duration(seconds: seconds));

VideoStatsSample _sample(
  List<(String rid, String? reason)> layers, {
  bool local = true,
}) =>
    VideoStatsSample(
      identity: 'me',
      name: 'me',
      source: CallStatsSource.screenShare,
      local: local,
      streams: [
        for (final (rid, reason) in layers)
          VideoStreamStats(
            id: 'o-$rid',
            rid: rid,
            width: 1280,
            height: 720,
            fps: 12,
            limitationReason: reason,
          ),
      ],
    );

({QualityLimitWatch watch, List<String> lines}) _watch() {
  final lines = <String>[];
  return (watch: QualityLimitWatch(log: lines.add), lines: lines);
}

void main() {
  test('logs when a cpu limit starts and ends, not on every sample', () {
    final w = _watch();
    w.watch
      ..observe(_sample([('f', 'none')]), at: _at(0))
      ..observe(_sample([('f', 'cpu')]), at: _at(5))
      ..observe(_sample([('f', 'cpu')]), at: _at(10))
      ..observe(_sample([('f', 'cpu')]), at: _at(15))
      ..observe(_sample([('f', 'none')]), at: _at(47));
    expect(w.lines, [
      'Video limit started: screenShare f cpu at 1280x720@12',
      'Video limit ended: screenShare f cpu after 42s',
    ]);
  });

  test('a switch from cpu to bandwidth ends one and starts the other', () {
    final w = _watch();
    w.watch
      ..observe(_sample([('f', 'cpu')]), at: _at(0))
      ..observe(_sample([('f', 'bandwidth')]), at: _at(10));
    expect(w.lines.skip(1), [
      'Video limit ended: screenShare f cpu after 10s',
      'Video limit started: screenShare f bandwidth at 1280x720@12',
    ]);
  });

  test('each simulcast layer is followed on its own', () {
    final w = _watch();
    w.watch
      ..observe(_sample([('q', 'none'), ('f', 'cpu')]), at: _at(0))
      ..observe(_sample([('q', 'none'), ('f', 'cpu')]), at: _at(5));
    expect(w.lines, ['Video limit started: screenShare f cpu at 1280x720@12']);
  });

  test('a missing reason keeps the limit open; other is not watched', () {
    final w = _watch();
    w.watch
      ..observe(_sample([('f', 'cpu')]), at: _at(0))
      ..observe(_sample([('f', null)]), at: _at(5))
      ..observe(_sample([('f', 'other')]), at: _at(9));
    expect(w.lines.last, 'Video limit ended: screenShare f cpu after 9s');
    expect(w.lines, hasLength(2));
  });

  test('a received track is ignored', () {
    final w = _watch();
    w.watch.observe(_sample([('f', 'cpu')], local: false), at: _at(0));
    expect(w.lines, isEmpty);
  });

  test('a layer that disappears or a track that ends closes its limit', () {
    final w = _watch();
    w.watch
      ..observe(_sample([('q', 'bandwidth'), ('f', 'cpu')]), at: _at(0))
      ..observe(_sample([('f', 'cpu')]), at: _at(4))
      ..endExcept(const {}, at: _at(20))
      ..endExcept(const {}, at: _at(30));
    expect(w.lines.skip(2), [
      'Video limit ended: screenShare q bandwidth after 4s (layer gone)',
      'Video limit ended: screenShare f cpu after 20s (track ended)',
    ]);
  });

  test('a live track keeps its limit open', () {
    final w = _watch();
    w.watch
      ..observe(_sample([('f', 'cpu')]), at: _at(0))
      ..endExcept({'out/me/screenShare'}, at: _at(5));
    expect(w.lines, hasLength(1));
  });
}
