// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How the microphone is encoded is asked for in the server's answer, live in a running call.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:slimm_api/api.dart' show LogLevel;
import 'package:slimm_rtc/src/microphone_sound.dart';
import 'package:slimm_rtc/src/microphone_sound_peer_connection.dart';

const _mic = 'm=audio 9 UDP/TLS/RTP/SAVPF 63 111\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'a=mid:0\r\n'
    'a=rtpmap:63 red/48000/2\r\n'
    'a=fmtp:63 111/111\r\n'
    'a=rtpmap:111 opus/48000/2\r\n'
    'a=fmtp:111 minptime=10;useinbandfec=1\r\n';
const _share = 'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'a=mid:1\r\n'
    'a=rtpmap:111 opus/48000/2\r\n'
    'a=fmtp:111 minptime=10;stereo=1;maxaveragebitrate=510000\r\n';
const _video = 'm=video 9 UDP/TLS/RTP/SAVPF 96\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'b=AS:900\r\n'
    'a=rtpmap:96 VP8/90000\r\n';
const _answer = 'v=0\r\n$_mic$_share$_video';

class _Connection implements rtc.RTCPeerConnection {
  final calls = <(String, String)>[];
  Object? refuse;

  @override
  Future<void> setLocalDescription(rtc.RTCSessionDescription d) async =>
      calls.add(('local', d.sdp!));

  @override
  Future<void> setRemoteDescription(rtc.RTCSessionDescription d) async {
    calls.add(('remote', d.sdp!));
    final error = refuse;
    refuse = null;
    if (error != null) throw error;
  }

  @override
  Future<rtc.RTCSessionDescription> createOffer(
      [Map<String, dynamic>? c]) async {
    calls.add(('create', ''));
    return rtc.RTCSessionDescription('offer', 'offer');
  }

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

rtc.RTCSessionDescription _offer([String sdp = 'offer']) =>
    rtc.RTCSessionDescription(sdp, 'offer');
rtc.RTCSessionDescription _answered() =>
    rtc.RTCSessionDescription(_answer, 'answer');

void main() {
  test('Standard caps the voice section alone and stays mono', () {
    final sdp = withMicrophoneSound(_answer, MicrophoneSound.voice);
    expect(sdp, contains('c=IN IP4 0.0.0.0\r\nb=TIAS:48000\r\na=mid:0'));
    expect('b=TIAS'.allMatches(sdp), hasLength(1));
    expect(sdp, contains(_share));
    expect(sdp, contains(_video));
    expect('stereo=1'.allMatches(sdp), hasLength(1));
  });

  test('Studio asks for the music encoder at its own rate', () {
    final sdp = withMicrophoneSound(_answer, MicrophoneSound.studio);
    expect(sdp, contains('b=TIAS:$kStudioMicrophoneBitrate\r\na=mid:0'));
    expect(sdp, contains('a=fmtp:111 minptime=10;useinbandfec=1;stereo=1\r\n'));
    expect(sdp, contains('a=fmtp:63 111/111\r\n'));
  });

  test('an opus section without parameters gets a line for them', () {
    final bare =
        _mic.replaceFirst('a=fmtp:111 minptime=10;useinbandfec=1\r\n', '');
    expect(withMicrophoneSound('v=0\r\n$bare', MicrophoneSound.studio),
        contains('a=rtpmap:111 opus/48000/2\r\na=fmtp:111 stereo=1\r\n'));
  });

  group('in a call', () {
    late _Connection inner;
    late LiveMicrophoneSound sound;
    late MicrophoneSoundPeerConnection pc;
    var open = true;

    setUp(() async {
      open = true;
      inner = _Connection();
      sound = LiveMicrophoneSound(
          open: () => open, diag: (_, {level = LogLevel.info}) {});
      pc = MicrophoneSoundPeerConnection(inner, sound);
      await pc.setLocalDescription(_offer());
      await pc.setRemoteDescription(_answered());
      inner.calls.clear();
    });

    test('Studio takes effect without asking the server', () async {
      await sound.setStudio(true);
      expect(inner.calls, [
        ('local', 'offer'),
        ('remote', withMicrophoneSound(_answer, MicrophoneSound.studio)),
      ]);
      await sound.setStudio(false);
      expect(inner.calls.last.$2,
          withMicrophoneSound(_answer, MicrophoneSound.voice));
    });

    test('a muted microphone waits for the unmute, as a new encoder opens it',
        () async {
      open = false;
      await sound.setStudio(true);
      expect(inner.calls, isEmpty);
      open = true;
      await sound.catchUp();
      expect(inner.calls.last.$2, contains('useinbandfec=1;stereo=1'));
      expect(inner.calls, hasLength(2));
      await sound.catchUp();
      expect(inner.calls, hasLength(2));
    });

    test('a weak link lowers the rate and keeps the encoder', () async {
      await sound.setStudio(true);
      await sound.setWeakLink(true);
      expect(inner.calls.last.$2,
          withMicrophoneSound(_answer, MicrophoneSound.studioWeakLink));
      expect(MicrophoneSound.studioWeakLink.music, isTrue);
    });

    test('an offer still out is left alone; its answer brings the change',
        () async {
      await pc.setLocalDescription(_offer('second'));
      inner.calls.clear();
      await sound.setStudio(true);
      expect(inner.calls, isEmpty);
      await pc.setRemoteDescription(_answered());
      expect(
          inner.calls.single.$2, contains('b=TIAS:$kStudioMicrophoneBitrate'));
    });

    test('a refused change goes back to what the call had', () async {
      inner.refuse = 'no';
      await sound.setStudio(true);
      expect(inner.calls.last,
          ('remote', withMicrophoneSound(_answer, MicrophoneSound.voice)));
    });

    test('a connection that closed is left alone', () async {
      await pc.close();
      await sound.setStudio(true);
      expect(inner.calls, isEmpty);
    });
  });
}
