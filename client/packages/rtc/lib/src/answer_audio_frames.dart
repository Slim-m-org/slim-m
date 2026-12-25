// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Asks our own Opus encoder for shorter audio frames, by way of the SFU's answer.
///
/// libwebrtc reads the frame length from `a=ptime` in the remote description and ignores the
/// `ptime` of a sender's encodings; see docs/research/mic-handling.md.
library;

final _direction = RegExp(r'^a=(sendrecv|sendonly|recvonly|inactive)$');

/// [answer] with every voice section asking for [frameMs] long frames, or left at the default 20 ms when null.
///
/// Stereo sections are a screen share's sound, which nobody talks over, so they keep the default.
String withAudioFrameMs(String answer, int? frameMs) {
  if (frameMs == null) return answer;
  final out = <String>[];
  for (final section in _sections(answer.split('\r\n'))) {
    if (!_takesVoice(section)) {
      out.addAll(section);
      continue;
    }
    for (final line in section) {
      if (line.startsWith('a=ptime:')) continue;
      out.add(line);
      if (_direction.hasMatch(line)) out.add('a=ptime:$frameMs');
    }
  }
  return out.join('\r\n');
}

/// The session part and then each media section, their lines in order.
List<List<String>> _sections(List<String> lines) {
  final sections = [<String>[]];
  for (final line in lines) {
    if (line.startsWith('m=')) sections.add([]);
    sections.last.add(line);
  }
  return sections;
}

bool _takesVoice(List<String> section) =>
    section.isNotEmpty &&
    section.first.startsWith('m=audio') &&
    !section.any(
      (line) => line.startsWith('a=fmtp:') && line.contains('stereo=1'),
    );
