// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:slimm_rtc/src/answer_audio_frames.dart';
import 'package:slimm_rtc/src/short_frames_peer_connection.dart';

String _sdp(List<String> lines) => lines.join('\r\n');

const _voice = [
  'm=audio 9 UDP/TLS/RTP/SAVPF 111 63',
  'a=rtpmap:111 opus/48000/2',
  'a=fmtp:111 minptime=10;useinbandfec=1',
  'a=recvonly',
];
const _shareSound = [
  'm=audio 9 UDP/TLS/RTP/SAVPF 111',
  'a=rtpmap:111 opus/48000/2',
  'a=fmtp:111 minptime=10;stereo=1',
  'a=recvonly',
];
const _camera = ['m=video 9 UDP/TLS/RTP/SAVPF 96', 'a=recvonly'];

class _RecordingConnection implements rtc.RTCPeerConnection {
  final remote = <rtc.RTCSessionDescription>[];

  @override
  Future<void> setRemoteDescription(rtc.RTCSessionDescription d) async =>
      remote.add(d);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('only the voice section asks for the shorter frame', () {
    final answer = _sdp(['v=0', ..._voice, ..._shareSound, ..._camera, '']);
    expect(
      withAudioFrameMs(answer, 10),
      _sdp([
        'v=0',
        ..._voice,
        'a=ptime:10',
        ..._shareSound,
        ..._camera,
        '',
      ]),
    );
  });

  test('a frame length the SFU named is replaced, not doubled', () {
    final answer = _sdp([..._voice, 'a=ptime:20']);
    expect('a=ptime'.allMatches(withAudioFrameMs(answer, 10)), hasLength(1));
    expect(withAudioFrameMs(answer, 10), contains('a=ptime:10'));
  });

  test('without a frame length the answer is untouched', () {
    final answer = _sdp([..._voice, 'a=ptime:20']);
    expect(withAudioFrameMs(answer, null), answer);
  });

  test('each answer reads the setting anew, and offers pass through', () async {
    int? frameMs;
    final inner = _RecordingConnection();
    final pc = ShortFramesPeerConnection(inner, () => frameMs);
    Future<void> remote(String type) =>
        pc.setRemoteDescription(rtc.RTCSessionDescription(_sdp(_voice), type));

    await remote('answer');
    frameMs = 10;
    await remote('answer');
    await remote('offer');
    frameMs = null;
    await remote('answer');

    expect(
      [for (final d in inner.remote) d.sdp!.contains('a=ptime:10')],
      [false, true, false, false],
    );
  });
}
