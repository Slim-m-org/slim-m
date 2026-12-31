// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What an encrypted call takes from the server's answer: no video codec but those encrypted whole.
library;

import 'readable_failure.dart';
import 'sealed_codecs.dart';

/// An answer with the codecs taken out that are not encrypted whole, and the sections left with none,
/// which it lets carry nothing.
typedef SealedAnswer = ({String sdp, List<String> withoutCodec});

final _section = RegExp(r'^m=', multiLine: true);
final _codec = RegExp(r'^a=rtpmap:(\d+) ([A-Za-z0-9-]+)/\d+$');
final _repairs = RegExp(r'^a=fmtp:(\d+) (?:.*;)?\s*apt=(\d+)\s*(?:;.*)?$');
final _aboutOne = RegExp(r'^a=(?:rtpmap|fmtp|rtcp-fb):\s*(\S*)');

/// Other line ends would let WebRTC read other lines than this does.
final _oddLineEnd = RegExp('\r(?!\n)|[\u2028\u2029]');

const _protection = {'red', 'ulpfec', 'flexfec-03'};

/// Throws [UnsafeAnswer] when a section cannot be read for certain.
SealedAnswer sealedAnswer(String sdp) {
  if (_oddLineEnd.hasMatch(sdp)) throw const UnsafeAnswer();
  final starts = [
    for (final match in _section.allMatches(sdp)) match.start,
    sdp.length,
  ];
  final out = StringBuffer(sdp.substring(0, starts.first));
  final withoutCodec = <String>[];
  for (var i = 0; i + 1 < starts.length; i++) {
    final section = sdp.substring(starts[i], starts[i + 1]);
    final kept = section.startsWith('m=video ') ? _sealed(section) : section;
    if (kept == null) withoutCodec.add(_midOf(section));
    out.write(kept ?? _silent(section));
  }
  return (sdp: out.toString(), withoutCodec: withoutCodec);
}

final _direction = RegExp(r'^a=(?:sendrecv|sendonly|recvonly|inactive)\s*$');

String _silent(String section) => [
      for (final line in section.trimRight().split('\n'))
        if (!_direction.hasMatch(line)) line.trimRight(),
      'a=inactive',
      '',
    ].join('\r\n');

String _midOf(String section) {
  final mids = [
    for (final line in section.split('\n'))
      if (line.startsWith('a=mid:')) line.substring(6).trim(),
  ];
  if (mids.length != 1) throw const UnsafeAnswer();
  return mids.single;
}

/// The section with only sealed codecs and their repair formats, or null when it lists none.
String? _sealed(String section) {
  final lines = section.split('\n');
  final head = lines.first.trimRight().split(' ');
  if (head.length < 4) throw const UnsafeAnswer();
  final names = <String, Set<String>>{};
  final repaired = <String, String>{};
  for (final line in lines.map((line) => line.trimRight())) {
    if (_codec.firstMatch(line) case final match?) {
      (names[match[1]!] ??= {}).add(match[2]!.toLowerCase());
    }
    if (_repairs.firstMatch(line) case final match?) {
      repaired[match[1]!] = match[2]!;
    }
  }
  bool only(String payload, bool Function(String name) allowed) =>
      names[payload]?.every(allowed) ?? false;
  final listed = head.sublist(3);
  final media = listed.where((p) => only(p, isSealedCodec)).toSet();
  if (media.isEmpty) return null;
  final kept = {
    ...media,
    for (final payload in listed)
      if (only(payload, _protection.contains) ||
          only(payload, (name) => name == 'rtx') &&
              media.contains(repaired[payload]))
        payload,
  };
  final end = lines.first.endsWith('\r') ? '\r' : '';
  return [
    '${[...head.take(3), ...listed.where(kept.contains)].join(' ')}$end',
    for (final line in lines.skip(1))
      if (_stays(line.trimRight(), kept)) line,
  ].join('\n');
}

/// A codec line this cannot read in full goes, as WebRTC might read it.
bool _stays(String line, Set<String> kept) {
  if (line.startsWith('a=rtpmap:') && !_codec.hasMatch(line)) return false;
  final about = _aboutOne.firstMatch(line)?.group(1);
  return about == null || about == '*' || kept.contains(about);
}

/// The server's answer cannot be taken without risking media in the clear.
class UnsafeAnswer implements Exception, ReadableFailure {
  const UnsafeAnswer();

  @override
  String toString() =>
      'The Space\'s answer would not keep this call encrypted.';
}
