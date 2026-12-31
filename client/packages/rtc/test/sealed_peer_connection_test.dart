// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An encrypted call covers its media before it is agreed on, whatever the server says, and stops what it cannot cover.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:slimm_rtc/src/call_seal.dart';
import 'package:slimm_rtc/src/call_sections.dart';
import 'package:slimm_rtc/src/sealed_answer.dart';
import 'package:slimm_rtc/src/sealed_codecs.dart';
import 'package:slimm_rtc/src/sealed_peer_connection.dart';

import 'support/seal_fakes.dart';

void main() {
  late FakeCryptors cryptors;
  late List<Object> broken;
  late CallSeal seal;
  late FakePeer peer;
  late SealedPeerConnection pc;
  final offer = rtc.RTCSessionDescription('', 'offer');
  final answer = rtc.RTCSessionDescription('', 'answer');

  tearDown(() => debugDefaultTargetPlatformOverride = null);

  setUp(() {
    cryptors = FakeCryptors();
    broken = [];
    seal = CallSeal(factory: cryptors, onBroken: broken.add)
      ..useOwnKey(1, keyNamed('a1'))
      ..named([('PA_a', 'ann'), ('PA_b', 'bob')])
      ..setKey('ann', 1, keyNamed('ann1'))
      ..setKey('bob', 1, keyNamed('bob1'));
    peer = FakePeer(cryptors.log);
    pc = SealedPeerConnection(peer, seal)..onTrack = (_) {};
  });

  Future<rtc.RTCRtpTransceiver> publish([String track = 'cam']) =>
      pc.addTransceiver(track: FakeTrack(track));

  Future<void> negotiate(Map<String, String?> sections) async {
    await pc.setRemoteDescription(soundOffer(sections));
    await pc.setLocalDescription(answer);
  }

  /// By mid, whose keys open what arrives there: a receiver uses the cryptor it got last.
  Map<String, String?> openedBy() => {
        for (final MapEntry(key: mid, value: receiver) in peer.byMid.entries)
          mid: cryptors.live
              .where((cryptor) => identical(cryptor.target, receiver))
              .lastOrNull
              ?.name,
      };

  test('a sender is encrypted before anyone can offer it', () async {
    await seal.ready();
    cryptors.log.clear();
    cryptors.hold = Completer();
    final adding = publish();
    await pumpEventQueue();
    final offering = pc.setLocalDescription(offer);
    await pumpEventQueue();
    expect(cryptors.log, isNot(contains('agreed offer')));
    cryptors.hold!.complete();
    await adding;
    await offering;
    expect(
      cryptors.log,
      ['added', 'send slot 1', 'send on', 'agreed offer'],
    );
  });

  test('every sender is covered, on the next connection too', () async {
    await publish();
    await publish();
    await SealedPeerConnection(FakePeer(cryptors.log), seal).addTransceiver();
    expect(cryptors.log.where((line) => line == 'send on'), hasLength(3));
  });

  test('a sender that cannot be covered comes off, and the call is told',
      () async {
    cryptors.failure = StateError('no cryptor');
    await expectLater(publish(), throwsStateError);
    expect(cryptors.log.last, 'taken off');
    expect(broken, hasLength(1));
  });

  test('a connection that closes under a publish does not end the call',
      () async {
    cryptors.hold = Completer();
    final adding = publish();
    await pumpEventQueue();
    await pc.close();
    cryptors.failure = StateError('connection not found');
    cryptors.hold!.complete();
    await expectLater(adding, throwsStateError);
    expect(broken, isEmpty);
  });

  test('without a key of its own nothing is sent', () async {
    await seal.ready();
    final keyless =
        SealedPeerConnection(peer, CallSeal(factory: FakeCryptors()));
    await expectLater(keyless.addTransceiver(), throwsA(isA<CallKeyMissing>()));
    expect(cryptors.log.last, 'taken off');
  });

  test('a receiver is covered before the answer', () async {
    await negotiate({'0': 'PA_a|TR_a'});
    final log = cryptors.log;
    expect(
      log.indexOf('open PA_a on'),
      inExclusiveRange(0, log.indexOf('agreed answer')),
    );
  });

  test('a receiver that cannot be covered blocks every later answer', () async {
    cryptors.failure = StateError('no cryptor');
    await pc.setRemoteDescription(soundOffer({'0': 'PA_a|TR_a'}));
    await expectLater(pc.setLocalDescription(answer), throwsStateError);
    cryptors.failure = null;
    await expectLater(pc.setLocalDescription(answer), throwsStateError);
    expect(cryptors.log, isNot(contains('agreed answer')));
    expect(broken, hasLength(1));
  });

  test('a track without a stream is opened with nobody\'s key', () {
    expect(participantOf(null), nobody);
    expect(participantOf('nobody|TR_a'), isNot(nobody));
    expect(participantOf('PA_a|TR_a'), 'PA_a');
  });

  group('sections used again', () {
    test('Ann leaves, Bob gets her section, Ann returns: both are heard',
        () async {
      await negotiate({'0': 'PA_a|TR_a'});
      await negotiate({'0': null});
      await negotiate({'0': 'PA_b|TR_b'});
      expect(openedBy(), {'0': 'open PA_b'});
      await negotiate({'0': 'PA_b|TR_b', '1': 'PA_a|TR_a'});
      expect(openedBy(), {'0': 'open PA_b', '1': 'open PA_a'});
    });

    test('Ann moves to a new section and Bob gets hers in one offer', () async {
      await negotiate({'0': 'PA_a|TR_a'});
      await negotiate({'0': 'PA_b|TR_b', '1': 'PA_a|TR_a'});
      expect(openedBy(), {'0': 'open PA_b', '1': 'open PA_a'});
    });

    test('Ann comes back to her own section and is heard', () async {
      await negotiate({'0': 'PA_a|TR_a'});
      await negotiate({'0': null});
      await negotiate({'0': 'PA_a|TR_a'});
      expect(openedBy(), {'0': 'open PA_a'});
    });

    for (final platform in [TargetPlatform.linux, TargetPlatform.android]) {
      test(
          'a section closed and opened again is covered anew on ${platform.name}',
          () async {
        debugDefaultTargetPlatformOverride = platform;
        await negotiate({'0': 'PA_a|TR_a'});
        await pc.setRemoteDescription(closingOffer('0'));
        await pc.setLocalDescription(answer);
        await negotiate({'0': 'PA_a|TR_a'});
        expect(openedBy(), {'0': 'open PA_a'});
        expect(broken, isEmpty);
      });
    }

    test('a section never stands without a cover while it changes hands',
        () async {
      await negotiate({'0': 'PA_a|TR_a'});
      await negotiate({'0': 'PA_b|TR_b'});
      expect(cryptors.log, isNot(contains('open PA_a gone')));
      await pc.dispose();
      expect(cryptors.live, isEmpty);
    });

    for (final (name, sdp) in [
      (
        'whose stream names no track',
        soundOffer({'0': 'PA_a|x', '1': 'PA_a|x'}).sdp!,
      ),
      (
        'that names its track elsewhere',
        soundOffer({'0': 'PA_a|TR_a', '1': 'PA_a|TR_a'})
            .sdp!
            .replaceAll('a=msid', 'a=ssrc:1 msid'),
      ),
      (
        'with two mids',
        soundOffer({'0': 'PA_a|TR_a', '1': 'PA_a|TR_a'})
            .sdp!
            .replaceFirst('a=mid:1', 'a=mid:0\r\na=mid:1'),
      ),
    ]) {
      for (final platform in [TargetPlatform.linux, TargetPlatform.android]) {
        test(
            'one track in two sections ends the call on ${platform.name}, $name',
            () async {
          debugDefaultTargetPlatformOverride = platform;
          final taken =
              pc.setRemoteDescription(rtc.RTCSessionDescription(sdp, 'offer'));
          await (platform == TargetPlatform.android
              ? expectLater(taken, throwsA(isA<CallKeyMissing>()))
              : taken);
          await expectLater(
            pc.setLocalDescription(answer),
            throwsA(isA<CallKeyMissing>()),
          );
          expect(cryptors.log, isNot(contains('agreed answer')));
          expect(broken, [isA<CallKeyMissing>()]);
        });
      }
    }

    test('two offers at once: neither answer goes out before its cover',
        () async {
      await seal.ready();
      cryptors.hold = Completer();
      await pc.setRemoteDescription(soundOffer({'0': 'PA_a|TR_a'}));
      final answers = [
        pc.setLocalDescription(answer),
        pc.setLocalDescription(answer),
      ];
      await pumpEventQueue();
      final late = cryptors.hold!;
      cryptors.hold = Completer();
      await pc.setRemoteDescription(
        soundOffer({'0': 'PA_a|TR_a', '1': 'PA_b|TR_b'}),
      );
      late.complete();
      await pumpEventQueue();
      expect(cryptors.log, isNot(contains('agreed answer')));
      cryptors.hold!.complete();
      await Future.wait(answers);
      expect(cryptors.log.last, 'agreed answer');
      expect(openedBy(), {'0': 'open PA_a', '1': 'open PA_b'});
    });

    test('the names given stay the same in every later offer', () {
      final names = SectionNames();
      String settle(Map<String, String?> sections) =>
          names.settle(soundOffer(sections).sdp!);
      settle({'0': 'PA_a|TR_a'});
      final once = settle({'0': 'PA_b|TR_b', '1': 'PA_a|TR_a'});
      expect(once, contains('a=msid:PA_a|TR_a TR_a~1\r\n'));
      expect(once, contains('a=msid:PA_b|TR_b TR_b\r\n'));
      expect(settle({'0': 'PA_b|TR_b', '1': 'PA_a|TR_a'}), once);
    });

    test('an offer without repeats is passed on as it came', () {
      final sdp = soundOffer({'0': 'PA_a|TR_a', '1': 'PA_b|TR_b'}).sdp!;
      expect(SectionNames().settle(sdp), sdp);
      expect(SectionNames().settle(''), '');
    });
  });

  group('codecs', () {
    rtc.RTCSessionDescription video(String type, String codec, [String? id]) =>
        rtc.RTCSessionDescription(
          'v=0\r\nm=video 9 X 96\r\na=mid:1\r\n'
          '${id == null ? '' : 'a=msid:- $id\r\n'}'
          'a=rtpmap:96 $codec/90000\r\n',
          type,
        );

    test('only those that are encrypted whole are asked for', () {
      refuseOpenCodecs(['', 'vp8', 'video/H264', 'audio/red']);
      for (final open in ['av1', 'video/AV1', 'vp9', 'video/H265']) {
        expect(
          () => refuseOpenCodecs([open]),
          throwsA(isA<UnsealableCodec>()),
        );
      }
    });

    test('a track offered in another is stopped first', () async {
      await publish();
      cryptors.log.clear();
      await pc.setLocalDescription(video('offer', 'AV1', 'cam'));
      expect(cryptors.log, ['sends null', 'stopped', 'agreed offer']);
    });

    test('a server that answers with another stops the track', () async {
      await publish();
      await pc.setLocalDescription(video('offer', 'VP8', 'cam'));
      cryptors.log.clear();
      await pc.setRemoteDescription(video('answer', 'AV1'));
      expect(cryptors.log, ['sends null', 'stopped', 'took answer']);
    });

    test('a stopped track stays stopped when the server answers again',
        () async {
      await publish();
      await pc.setLocalDescription(video('offer', 'AV1', 'cam'));
      cryptors.log.clear();
      await pc.setRemoteDescription(video('answer', 'AV1'));
      expect(cryptors.log, ['took answer']);
    });

    test('the server cannot name another track to stop', () async {
      await publish();
      await pc.setLocalDescription(video('offer', 'VP8', 'cam'));
      cryptors.log.clear();
      await pc.setRemoteDescription(video('answer', 'AV1', 'other'));
      expect(cryptors.log, ['sends null', 'stopped', 'took answer']);
    });

    test('an answer for a section never offered ends the call', () async {
      await publish();
      await pc.setLocalDescription(video('offer', 'VP8', 'cam'));
      await expectLater(
        pc.setRemoteDescription(
          rtc.RTCSessionDescription(
            video('answer', 'AV1').sdp!.replaceFirst('mid:1', 'mid:7'),
            'answer',
          ),
        ),
        throwsA(isA<UnsafeAnswer>()),
      );
      expect(cryptors.log, isNot(contains('took answer')));
      expect(broken, [isA<UnsafeAnswer>()]);
    });

    test('an open codec behind a sealed one is not taken', () async {
      await publish();
      await pc.setLocalDescription(video('offer', 'VP8', 'cam'));
      await pc.setRemoteDescription(
        rtc.RTCSessionDescription(
          'v=0\r\nm=video 9 X 96 98\r\na=mid:1\r\n'
              'a=rtpmap:96 H264/90000\r\na=rtpmap:98 AV1/90000\r\n',
          'answer',
        ),
      );
      expect(peer.taken.last.sdp, isNot(contains('98')));
      expect(peer.taken.last.sdp, contains('m=video 9 X 96\r\n'));
    });

    /// Sections as (name, codec), a closed one without a name; the first carries the others.
    rtc.RTCSessionDescription offerOf(List<(String?, String)> sections) =>
        rtc.RTCSessionDescription(
          [
            'v=0\r\na=group:BUNDLE',
            for (final (n, (name, _)) in sections.indexed)
              if (name != null) ' $n',
            '\r\n',
            for (final (n, (name, codec)) in sections.indexed)
              'm=video ${name == null ? 0 : 9} X 96\r\na=mid:$n\r\n'
                  '${name == null ? '' : 'a=msid:- $name\r\n'}'
                  'a=rtpmap:96 $codec/90000\r\n',
          ].join(),
          'offer',
        );

    test('the section that carries all others goes silent but stays', () async {
      await publish();
      await publish('share');
      cryptors.log.clear();
      await pc.setLocalDescription(offerOf([('cam', 'AV1'), ('share', 'VP8')]));
      expect(cryptors.log, ['sends null', 'agreed offer']);
      await pc.setRemoteDescription(video('answer', 'AV1'));
      expect(peer.taken.last.sdp, contains('a=inactive'));
      cryptors.log.clear();
      await pc.setLocalDescription(offerOf([('cam', 'VP8'), ('share', 'AV1')]));
      expect(cryptors.log, ['sends null', 'stopped', 'agreed offer']);
    });

    test('a cover goes once its section is closed on both sides', () async {
      await publish();
      await publish('share');
      await pc.setLocalDescription(offerOf([('cam', 'VP8'), ('share', 'VP8')]));
      await pc.setRemoteDescription(answer);
      cryptors.log.clear();
      await pc.setLocalDescription(offerOf([('cam', 'VP8'), (null, 'VP8')]));
      // Added after the offer, under the name the closed section had.
      await publish('share');
      expect(cryptors.log, isNot(contains('send gone')));
      await pc.setRemoteDescription(answer);
      await pumpEventQueue();
      expect(cryptors.log.where((line) => line == 'send gone'), hasLength(1));
      expect(cryptors.live, hasLength(2));
    });

    test('no cover goes while a sender goes by an unknown name', () async {
      await publish();
      await pc.setLocalDescription(offerOf([('cam', 'VP8')]));
      await pc.setRemoteDescription(answer);
      await pc.setLocalDescription(offerOf([('renamed', 'VP8')]));
      await pc.setRemoteDescription(answer);
      await pumpEventQueue();
      expect(cryptors.log, isNot(contains('send gone')));
    });

    test('the first codec of each video section is read by its track', () {
      final sections = videoSectionsIn('v=0\r\nm=audio 9 X 111\r\n'
          'a=rtpmap:111 opus/48000\r\nm=video 9 X 98 97\r\na=mid:1\r\n'
          'a=msid:- cam\r\na=rtpmap:97 rtx/90000\r\na=rtpmap:98 H264/90000\r\n');
      expect(sections, [(mid: '1', track: 'cam', codec: 'h264')]);
    });
  });
}
