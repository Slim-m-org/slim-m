// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// In an encrypted call a stopped share gives its encoders back as in any other,
/// and what covered it stays until nothing can leave uncovered.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:slimm_rtc/src/call_seal.dart';
import 'package:slimm_rtc/src/freeing_peer_connection.dart';
import 'package:slimm_rtc/src/sealed_peer_connection.dart';

import 'support/seal_fakes.dart';

class _Sender extends FakeSender {
  _Sender(super.log, super.track, this.senderId);

  @override
  final String senderId;
}

class _Section extends FakeTransceiver {
  _Section(super.log, {required super.track, required super.mid});

  late final _own = _Sender(log, track, 'sender ${track?.id}');

  @override
  rtc.RTCRtpSender get sender => _own;

  @override
  Future<void> stop() async => log.add('${track?.id} stopped');
}

class _Track extends FakeTrack {
  _Track(super.id, this.kind);

  @override
  final String kind;
}

/// Offers what was added, each closed section as the port 0 it is.
class _Peer extends FakePeer {
  _Peer(super.log);

  final _sections = <_Section>[];

  @override
  Future<rtc.RTCRtpTransceiver> addTransceiver({
    rtc.MediaStreamTrack? track,
    rtc.RTCRtpMediaType? kind,
    rtc.RTCRtpTransceiverInit? init,
  }) async {
    final made = _Section(log, track: track, mid: '${_sections.length}');
    _sections.add(made);
    return made;
  }

  bool _isClosed(_Section section) =>
      log.contains('${section.track?.id} stopped');

  @override
  Future<rtc.RTCSessionDescription> createOffer([
    Map<String, dynamic>? constraints,
  ]) async {
    final open = _sections.where((section) => !_isClosed(section));
    return rtc.RTCSessionDescription(
      [
        'v=0\r\na=group:BUNDLE ${open.map((s) => s.mid).join(' ')}\r\n',
        for (final section in _sections)
          _isClosed(section)
              ? 'm=${section.track!.kind} 0 X 96\r\na=mid:${section.mid}\r\n'
                  'a=inactive\r\na=rtpmap:96 VP8/90000\r\n'
              : 'm=${section.track!.kind} 9 X 96\r\na=mid:${section.mid}\r\n'
                  'a=msid:- ${section.track!.id}\r\na=rtpmap:96 VP8/90000\r\n',
      ].join(),
      'offer',
    );
  }
}

void main() {
  late FakeCryptors cryptors;
  late List<Object> broken;
  late FreeingPeerConnection pc;

  setUp(() async {
    cryptors = FakeCryptors();
    broken = [];
    final seal = CallSeal(factory: cryptors, onBroken: broken.add)
      ..useOwnKey(1, keyNamed('a1'));
    pc = FreeingPeerConnection(
      SealedPeerConnection(_Peer(cryptors.log), seal),
      web: false,
    );
  });

  Future<rtc.RTCRtpTransceiver> publish(String track, String kind) =>
      pc.addTransceiver(track: _Track(track, kind));

  Future<void> offer() async => pc.setLocalDescription(await pc.createOffer());

  Future<void> answered() async {
    await pc.setRemoteDescription(rtc.RTCSessionDescription('', 'answer'));
    await pumpEventQueue();
  }

  Iterable<String> covers(String what) =>
      cryptors.log.where((line) => line == 'send $what');

  test('five shares leave one microphone and its cover behind', () async {
    await publish('mic', 'audio');
    await offer();
    await answered();

    for (var n = 0; n < 5; n++) {
      final share = await publish('share$n', 'video');
      await offer();
      await answered();

      await pc.removeTrack(share.sender);
      expect(cryptors.log, contains('share$n stopped'));
      await offer();
      expect(covers('gone'), hasLength(n),
          reason: 'the server may still take a last frame');
      await answered();
      expect(covers('gone'), hasLength(n + 1));
    }

    expect(cryptors.live, hasLength(1));
    expect(cryptors.log, isNot(contains('mic stopped')));
    expect(broken, isEmpty);
  });

  test('a share published first is emptied, keeps its section and its cover',
      () async {
    final share = await publish('share', 'video');
    await publish('mic', 'audio');
    await offer();
    await answered();

    await pc.removeTrack(share.sender);
    await offer();
    await answered();

    expect(cryptors.log, contains('taken off'));
    expect(cryptors.log, isNot(contains('share stopped')));
    expect(covers('gone'), isEmpty);
    expect(broken, isEmpty);
  });
}
