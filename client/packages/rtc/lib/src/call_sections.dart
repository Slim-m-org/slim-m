// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What an encrypted call reads and settles in session descriptions, section by section.
library;

/// The participant id nobody has: no server can give one with a bar in it (see `CallSeal.named`).
const nobody = 'nobody|';

/// The participant a LiveKit stream id (`PA_x|TR_y`) names, or [nobody].
String participantOf(String? streamId) {
  final participant = (streamId ?? '').split('|').first;
  return participant.isEmpty ? nobody : participant;
}

/// A video section: the track it carries and the codec it lists first, each when it says so.
typedef VideoSection = ({String mid, String? track, String? codec});

final _sectionStart = RegExp(r'^m=', multiLine: true);
final _mid = RegExp(r'^a=mid:(\S+)', multiLine: true);
final _msid = RegExp(r'^a=msid:\S+ (\S+)', multiLine: true);

List<VideoSection> videoSectionsIn(String sdp) => [
      for (final section in sdp.split(_sectionStart).skip(1))
        if (section.startsWith('video'))
          (
            mid: _mid.firstMatch(section)?.group(1) ?? '',
            track: _msid.firstMatch(section)?.group(1),
            codec: _firstCodec(section),
          ),
    ];

/// The tracks an offer still has a place for; a closed section names none.
Set<String> tracksIn(String sdp) => {
      for (final section in sdp.split(_sectionStart).skip(1))
        if (!_closed.hasMatch(section))
          if (_msid.firstMatch(section)?.group(1) case final track?) track,
    };

final _closed = RegExp(r'^\w+ 0 ');

String? _firstCodec(String section) {
  final payload = section.split(RegExp(r'\s+')).elementAtOrNull(3);
  return RegExp('^a=rtpmap:$payload ([^/]+)/', multiLine: true)
      .firstMatch(section)
      ?.group(1)
      ?.toLowerCase();
}

/// Gives a track id that an earlier section already has a name of its own in every later one.
///
/// A receiver keeps the id of the first track it got, for life. When that track comes back in
/// another section, two receivers carry one id, and whoever looks one up may get the other.
class SectionNames {
  final _firstMid = <String, String>{};

  String settle(String offer) {
    final starts = [
      for (final match in _sectionStart.allMatches(offer)) match.start,
      offer.length,
    ];
    if (starts.length == 1) return offer;
    final settled = StringBuffer(offer.substring(0, starts.first));
    for (var i = 0; i + 1 < starts.length; i++) {
      settled.write(_section(offer.substring(starts[i], starts[i + 1])));
    }
    return settled.toString();
  }

  /// LiveKit reads the track off the stream id, so only a section that names it there is changed.
  String _section(String section) {
    final mid = _mid.firstMatch(section)?.group(1);
    final track = _msid.firstMatch(section)?.group(1);
    if (mid == null || track == null) return section;
    if (_firstMid.putIfAbsent(track, () => mid) == mid) return section;
    return section.replaceAllMapped(
      RegExp('(msid:\\S+\\|TR\\S*) ${RegExp.escape(track)}(?=\\s|\$)'),
      (match) => '${match[1]} $track~$mid',
    );
  }
}
