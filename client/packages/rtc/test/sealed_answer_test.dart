// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An answer keeps the video codecs that are encrypted whole with their repair formats, and no other.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/src/sealed_answer.dart';

String _video(String payloads, List<String> lines) => [
      'm=video 9 UDP/TLS/RTP/SAVPF $payloads',
      'a=mid:1',
      ...lines,
      '',
    ].join('\r\n');

void main() {
  const head = 'v=0\r\ns=-\r\n';
  const audio = 'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\n'
      'a=rtpmap:111 opus/48000/2\r\n';

  test('an answer with sealed codecs only is passed on as it came', () {
    final sdp = head +
        audio +
        _video('96 97 102 103 116 117', [
          'a=rtpmap:96 VP8/90000',
          'a=rtcp-fb:96 nack pli',
          'a=rtcp-fb:* transport-cc',
          'a=rtpmap:97 rtx/90000',
          'a=fmtp:97 apt=96',
          'a=rtpmap:102 H264/90000',
          'a=fmtp:102 level-asymmetry-allowed=1;packetization-mode=1',
          'a=rtpmap:103 rtx/90000',
          'a=fmtp:103 apt=102',
          'a=rtpmap:116 red/90000',
          'a=rtpmap:117 ulpfec/90000',
        ]);
    expect(sealedAnswer(sdp).sdp, sdp);
    expect(sealedAnswer(sdp).withoutCodec, isEmpty);
  });

  test('open codecs go, with their repair formats and every line about them',
      () {
    final checked = sealedAnswer(
      head +
          audio +
          _video('98 99 96 97', [
            'a=rtpmap:98 AV1/90000',
            'a=rtcp-fb:98 nack',
            'a=rtpmap:99 rtx/90000',
            'a=fmtp:99 apt=98',
            'a=rtpmap:96 VP8/90000',
            'a=rtpmap:97 rtx/90000',
            'a=fmtp:97 apt=96',
          ]),
    );
    expect(
      checked.sdp,
      head +
          audio +
          _video('96 97', [
            'a=rtpmap:96 VP8/90000',
            'a=rtpmap:97 rtx/90000',
            'a=fmtp:97 apt=96',
          ]),
    );
    expect(checked.withoutCodec, isEmpty);
  });

  for (final (name, payloads, lines) in [
    ('only open ones', '98', ['a=rtpmap:98 AV1/90000']),
    ('a payload it does not explain', '98', <String>[]),
    (
      'a payload with two names',
      '96',
      ['a=rtpmap:96 VP8/90000', 'a=rtpmap:96 AV1/90000'],
    ),
    (
      'repair formats alone',
      '97 116',
      ['a=rtpmap:97 rtx/90000', 'a=fmtp:97 apt=96', 'a=rtpmap:116 red/90000'],
    ),
  ]) {
    test('a section with $name has no codec to send in', () {
      expect(
        sealedAnswer(head + _video(payloads, lines)).withoutCodec,
        ['1'],
      );
    });
  }

  test('a section with no codec to send in carries nothing', () {
    for (final direction in ['a=recvonly', 'a=sendrecv', 'a=x']) {
      final sdp = sealedAnswer(
        '$head${_video('98', [direction, 'a=rtpmap:98 AV1/90000'])}$audio',
      ).sdp;
      final video = sdp.split('m=')[1];
      expect(
        RegExp('a=(?:send|recv|inactive).*').allMatches(video).map((m) => m[0]),
        ['a=inactive'],
      );
      expect(video, startsWith('video 9 '), reason: 'closed, it cuts all off');
      expect(sdp, endsWith(audio));
    }
  });

  test('a name written so that only WebRTC may read it is dropped', () {
    for (final line in [
      'a=rtpmap:96\tAV1/90000',
      'a=rtpmap:96  AV1/90000',
      'a=rtpmap:096 AV1/90000',
      'a=rtpmap: 96 AV1/90000',
    ]) {
      final sdp = sealedAnswer(
        head + _video('96', ['a=rtpmap:96 VP8/90000', line]),
      ).sdp;
      expect(sdp, isNot(contains('AV1')), reason: line);
    }
  });

  test('an answer that can be read in two ways is refused', () {
    for (final sdp in [
      '$head${_video('96', ['a=rtpmap:96 VP8/90000'])}a=x\ra=y\r\n',
      '$head${_video('96', ['a=x\u2028m=audio 9 X 1'])}',
      '$head${_video('98', ['a=mid:2', 'a=rtpmap:98 AV1/90000'])}',
      '${head}m=video 9\r\na=mid:1\r\n',
    ]) {
      expect(() => sealedAnswer(sdp), throwsA(isA<UnsafeAnswer>()));
    }
  });
}
