// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The text the call stats panel shows for one sample.
///
/// Plain strings in and out so the wording is testable without a widget tree.
library;

import 'package:slimm_rtc/rtc.dart';

/// The heading of a sample's card.
String callStatsTitle(VideoStatsSample s) {
  final what = s.source == CallStatsSource.camera ? 'camera' : 'screen share';
  return s.local ? 'You, sending $what' : '${s.name}, $what';
}

/// The lines for one stream: size, rate and codec first, then what is going
/// wrong.
List<String> callStatsStreamLines(VideoStreamStats s, {required bool local}) {
  final head = (s.active == false ? _idleHead(s) : _activeHead(s)).join('  ');
  final trouble = local ? _sendTrouble(s) : _receiveTrouble(s);
  final path = videoCodecPathLabel(s);
  final second = [
    if (path != null) videoCodecPathLine(path, local: local),
    _link(s),
  ].where((part) => part.isNotEmpty).join('  ');
  return [head, if (second.isNotEmpty) second, if (trouble.isNotEmpty) trouble];
}

List<String> _idleHead(VideoStreamStats s) => [
  if (s.rid != null) 'layer ${s.rid}',
  'not sending',
];

List<String> _activeHead(VideoStreamStats s) {
  final size = s.width == null || s.height == null
      ? null
      : '${s.width}x${s.height}';
  final fps = s.fps == null ? null : '${s.fps!.round()} fps';
  final measures = [
    if (size != null || fps != null) [?size, ?fps].join(' '),
    if (s.bitrateBps != null) _rate(s),
    ?s.codec,
  ];
  return [
    if (s.rid != null) 'layer ${s.rid}',
    if (measures.isEmpty) 'waiting for data' else ...measures,
  ];
}

/// How a stream is coded: our own encoder, or this device's decoder for one we
/// watch, which says nothing about how the sender encodes.
String videoCodecPathLine(String path, {required bool local}) =>
    local ? 'Encoding: $path' : 'Decoded here: $path';

/// Who one audio row is about.
String callStatsAudioTitle(NamedWindow w) => w.local ? 'You, sending' : w.name;

/// What the last minute of one person's audio looked like.
String callStatsAudioLine(NamedWindow w) {
  final win = w.window;
  return [
    if (w.local) ...[
      if (win.kbps != null) '${win.kbps!.round()} kbps',
    ] else ...[
      if (win.concealShare != null) 'breaking up ${_pct(win.concealShare!)}',
      if (win.jitterMs != null) 'jitter ${win.jitterMs!.round()} ms',
      if (win.bufferMs != null) 'buffer ${win.bufferMs!.round()} ms',
    ],
    if (win.lossShare != null) 'loss ${_pct(win.lossShare!)}',
    if (win.rttMs != null) 'rtt ${win.rttMs!.round()} ms',
  ].join('  ');
}

String _pct(double share) => '${(share * 100).toStringAsFixed(1)}%';

/// Label and value pairs for the connection section.
///
/// The route comes from the first video sample that has one; the round trip
/// falls back to the audio windows when no video is flowing.
List<({String label, String value})> callStatsConnectionRows(
  List<VideoStatsSample> samples,
  List<NamedWindow> windows,
) {
  final t = samples.map((s) => s.transport).nonNulls.firstOrNull;
  final rtt =
      t?.rttMs ?? windows.map((w) => w.window.rttMs).nonNulls.firstOrNull;
  final path = t == null
      ? null
      : [
          t.relayed ? 'Relayed via TURN' : 'Direct',
          if (t.localType != null) t.localType!,
          if (t.protocol != null) t.protocol!,
        ].join('  ');
  return [
    if (path != null) (label: 'Route', value: path),
    if (rtt != null) (label: 'Round trip', value: '${rtt.round()} ms'),
    if (t?.availableOutgoingBps != null)
      (label: 'Can send', value: _mbps(t!.availableOutgoingBps!)),
  ];
}

String _count(int n, String one, String many) => '$n ${n == 1 ? one : many}';

String _rate(VideoStreamStats s) {
  final measured = _mbps(s.bitrateBps!);
  final target = s.targetBitrateBps == null
      ? ''
      : ' of ${_mbps(s.targetBitrateBps!)}';
  return '$measured$target';
}

String _mbps(double bps) => '${(bps / 1e6).toStringAsFixed(2)} Mbps';

String _sendTrouble(VideoStreamStats s) {
  final reason = s.limitationReason;
  return [
    if (reason != null && reason != 'none') _limitText(reason),
    if ((s.limitationResolutionChanges ?? 0) > 0)
      _count(s.limitationResolutionChanges!, 'size change', 'size changes'),
    if ((s.pliCount ?? 0) > 0)
      _count(s.pliCount!, 'keyframe request', 'keyframe requests'),
  ].join('  ');
}

/// Why the encoder sent less than asked: it lowers quality by itself.
String _limitText(String reason) => switch (reason) {
  'cpu' => 'CPU limited, lowered automatically',
  'bandwidth' => 'lowered automatically, the connection cannot carry more',
  _ => 'lowered automatically ($reason)',
};

/// How the packets of one stream fared on the way: loss, jitter, buffer and, when sending, the viewer's round trip.
String _link(VideoStreamStats s) => [
  if (s.lossShare != null)
    'loss ${_pct(s.lossShare!)}'
  else if ((s.packetsLost ?? 0) > 0)
    '${_count(s.packetsLost!, 'packet', 'packets')} lost',
  if (s.jitterMs != null) 'jitter ${s.jitterMs!.round()} ms',
  if (s.jitterBufferMs != null) 'buffer ${s.jitterBufferMs!.round()} ms',
  if (s.rttMs != null) 'rtt ${s.rttMs!.round()} ms',
].join('  ');

String _receiveTrouble(VideoStreamStats s) => [
  if ((s.freezeCount ?? 0) > 0)
    '${_count(s.freezeCount!, 'freeze', 'freezes')} (${(s.freezeSeconds ?? 0).toStringAsFixed(1)} s)',
  if ((s.framesDropped ?? 0) > 0)
    '${_count(s.framesDropped!, 'frame', 'frames')} dropped',
].join('  ');
