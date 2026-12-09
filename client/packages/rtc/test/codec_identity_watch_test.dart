// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one line logged when a track's encoder or decoder changes.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/codec_identity_watch.dart';

VideoStatsSample _sample(
  List<(String?, bool?)> layers, {
  bool local = true,
}) =>
    VideoStatsSample(
      identity: 'u2',
      name: 'Riley',
      source: CallStatsSource.screenShare,
      local: local,
      streams: [
        for (final (i, (name, efficient)) in layers.indexed)
          VideoStreamStats(
            id: 's$i',
            implementation: name,
            powerEfficient: efficient,
          ),
      ],
    );

({CodecIdentityWatch watch, List<String> lines}) _watch() {
  final lines = <String>[];
  return (watch: CodecIdentityWatch(log: lines.add), lines: lines);
}

void main() {
  test('names the first encoder, then logs a fallback once', () {
    final w = _watch();
    w.watch
      ..observe(_sample([('MediaFoundation (NVIDIA)', true)]))
      ..observe(_sample([('MediaFoundation (NVIDIA)', true)]))
      ..observe(_sample([('OpenH264', false)]))
      ..observe(_sample([('OpenH264', false)]));
    expect(w.lines, [
      'Encoder for screenShare: MediaFoundation (NVIDIA) (power efficient: yes)',
      'Encoder for screenShare changed: MediaFoundation (NVIDIA) -> OpenH264 '
          '(power efficient: no)',
    ]);
  });

  test('a simulcast adapter with mixed layers names both', () {
    final w = _watch();
    w.watch.observe(_sample([('OpenH264', false), ('NVENC', true)]));
    expect(w.lines.single,
        'Encoder for screenShare: OpenH264, NVENC (power efficient: mixed)');
  });

  test('a power efficiency flip alone is a change', () {
    final w = _watch();
    w.watch
      ..observe(_sample([('libvpx', null)]))
      ..observe(_sample([('libvpx', false)]));
    expect(w.lines.last,
        'Encoder for screenShare changed: libvpx -> libvpx (power efficient: no)');
  });

  test('a decoder names whose share it decodes', () {
    final w = _watch();
    w.watch
      ..observe(_sample([('D3D11VA', true)], local: false))
      ..observe(_sample([('libvpx', false)], local: false));
    expect(w.lines.last,
        'Decoder for screenShare from u2 changed: D3D11VA -> libvpx (power efficient: no)');
  });

  test('a sample with no name keeps the last one quietly', () {
    final w = _watch();
    w.watch
      ..observe(_sample([('NVENC', true)]))
      ..observe(_sample([(null, null)]))
      ..observe(_sample([('NVENC', true)]));
    expect(w.lines, hasLength(1));
  });

  test('a forgotten track logs its first codec again', () {
    final w = _watch();
    w.watch
      ..observe(_sample([('NVENC', true)]))
      ..forgetExcept(const {})
      ..observe(_sample([('NVENC', true)]));
    expect(w.lines, hasLength(2));
    expect(w.lines.last, isNot(contains('changed')));
  });
}
