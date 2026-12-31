// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A track taken off a call leaves no live sender behind, as each one keeps its encoders until the call ends.
///
/// Runs livekit's own publish and unpublish over the connection a call really uses.
library;

// ignore_for_file: invalid_use_of_internal_member, implementation_imports

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/src/bundle_carrier.dart';
import 'package:slimm_rtc/src/freeing_peer_connection.dart';
import 'package:slimm_rtc/src/publish_withdrawal.dart';
import 'package:slimm_rtc/src/start_bitrate_room.dart';

import 'support/native_peer.dart';
import 'support/unserved_room.dart';

class _Track extends Fake implements rtc.MediaStreamTrack {
  _Track(this.id, this.kind);

  @override
  final String id;
  @override
  final String kind;
  @override
  bool enabled = true;
  @override
  rtc.StreamTrackCallback? onEnded;
  @override
  rtc.StreamTrackCallback? onMute;
  @override
  rtc.StreamTrackCallback? onUnMute;
  @override
  Future<void> stop() async {}
}

class _Stream extends Fake implements rtc.MediaStream {
  @override
  Future<void> dispose() async {}
}

lk.LocalVideoTrack _video(String id, lk.TrackSource source) =>
    lk.LocalVideoTrack(
      source,
      _Stream(),
      _Track(id, 'video'),
      source == lk.TrackSource.camera
          ? const lk.CameraCaptureOptions()
          : const lk.ScreenShareCaptureOptions(),
    );

/// A browser's connection: a removed track leaves its sender empty at once.
class _Browser extends Fake implements rtc.RTCPeerConnection {
  String offer = 'v=0\r\n';

  @override
  Future<rtc.RTCSessionDescription> createOffer([
    Map<String, dynamic>? constraints,
  ]) async =>
      rtc.RTCSessionDescription(offer, 'offer');

  @override
  Future<rtc.RTCRtpTransceiver> addTransceiver({
    rtc.MediaStreamTrack? track,
    rtc.RTCRtpMediaType? kind,
    rtc.RTCRtpTransceiverInit? init,
  }) async =>
      _Section(_BrowserSender(track));

  @override
  Future<bool> removeTrack(rtc.RTCRtpSender sender) async {
    (sender as _BrowserSender).track = null;
    return true;
  }
}

class _BrowserSender extends Fake implements rtc.RTCRtpSender {
  _BrowserSender(this.track);

  @override
  rtc.MediaStreamTrack? track;
  @override
  String get senderId => '0';
}

class _Section extends Fake implements rtc.RTCRtpTransceiver {
  _Section(this.sender);

  @override
  final _BrowserSender sender;
  String? agreedMid;

  /// The browser plugin throws here until an offer has been set.
  @override
  String get mid => agreedMid!;
  int stops = 0;

  @override
  Future<void> stop() async => stops++;
}

Future<rtc.RTCRtpTransceiver> _add(rtc.RTCPeerConnection pc, String id) =>
    pc.addTransceiver(
      track: _Track(id, 'video'),
      kind: rtc.RTCRtpMediaType.RTCRtpMediaTypeVideo,
      init: rtc.RTCRtpTransceiverInit(),
    );

const _withBackup = lk.VideoPublishOptions(
  videoCodec: 'vp9',
  backupVideoCodec: lk.BackupVideoCodec(codec: 'vp8'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late NativePeers native;
  late lk.Room room;
  late lk.LocalParticipant me;
  var sids = 0;

  setUp(() async {
    native = NativePeers()..install();
    room = buildRoomWithStartBitrate(const lk.RoomOptions());
    me = await joinUnserved(room);
  });

  /// Runs [publish], answering its request for the track [cid] as the server does.
  Future<T> answered<T>(String cid, Future<T> Function() publish) async {
    final done = publish();
    await pumpEventQueue();
    answerPublish(room, cid, 'TR_${sids++}');
    return done;
  }

  Future<lk.LocalTrackPublication> publish(
    String id, {
    lk.TrackSource source = lk.TrackSource.screenShareVideo,
    lk.VideoPublishOptions? options,
  }) =>
      answered(
        id,
        () => me.publishVideoTrack(_video(id, source), publishOptions: options),
      );

  test('ten shares in one call leave only the running one sending', () async {
    for (var n = 0; n < 10; n++) {
      final share = await publish('share-$n');
      expect(native.live.map((s) => s.track), ['share-$n']);
      await me.removePublishedTrack(share.sid);
      expect(native.live, isEmpty, reason: 'share $n keeps its encoders');
    }
  });

  test('a second codec that livekit lost track of goes with its share',
      () async {
    final share = await publish('share', options: _withBackup);
    await publish('cam', source: lk.TrackSource.camera);
    await expectLater(
      me.publishAdditionalCodecForPublication(share, 'vp8'),
      throwsA(isA<PlatformException>()),
    );
    expect(native.live, hasLength(3));

    await me.removePublishedTrack(share.sid);
    await room.engine.publisher!.pc.createOffer();
    expect(native.live.map((s) => s.track), ['cam']);
  });

  test('a track sent again before the next offer is left alone', () async {
    final pc = room.engine.publisher!.pc;
    final first = await _add(pc, 'share');
    await _add(pc, 'share');
    await pc.removeTrack(first.sender);
    await _add(pc, 'share');
    await pc.createOffer();
    expect(native.live, hasLength(1));
    expect(native.senders.last.stopped, isFalse);
  });

  test('a share that stops leaves the camera alone', () async {
    await publish('cam', source: lk.TrackSource.camera);
    final share = await publish('share');
    await me.removePublishedTrack(share.sid);
    expect(native.live.map((s) => s.track), ['cam']);
  });

  test('a camera published again at another size leaves no sender', () async {
    final first = await publish('low', source: lk.TrackSource.camera);
    await me.removePublishedTrack(first.sid);
    await publish('high', source: lk.TrackSource.camera);
    expect(native.live.map((s) => s.track), ['high']);
  });

  test('a publish that got no answer leaves no sender', () async {
    await publish('lost');
    expect(await withdrawSender(room.engine.publisher!.pc, 'lost'), isTrue);
    expect(native.live, isEmpty);
  });

  test('a share still stops when its sender cannot be freed', () async {
    final share = await publish('share');
    native.refusesToStop = true;
    await me.removePublishedTrack(share.sid);
    expect(native.senders.single.track, isNull, reason: 'nothing is sent');
    expect(me.trackPublications, isEmpty);
  });

  group('on iOS and macOS, where a new section has no id of its own', () {
    late rtc.RTCPeerConnection pc;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      native.goesByMid = true;
      native.agreeOnData();
      pc = room.engine.publisher!.pc;
    });
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('a stopped share goes, and a camera just added stays', () async {
      final share = await _add(pc, 'share');
      await negotiate(room);
      await _add(pc, 'cam');
      await pc.removeTrack(share.sender);
      expect(native.live.map((s) => s.track), ['cam']);
    });

    test('a share stopped before its first offer goes with a later one',
        () async {
      await _add(pc, 'cam');
      final share = await _add(pc, 'share');
      await pc.removeTrack(share.sender);
      expect(native.live, hasLength(2), reason: 'the camera could be hit');
      await negotiate(room);
      await negotiate(room);
      expect(native.live.map((s) => s.track), ['cam']);
    });
  });

  group('the first section, which carries all others,', () {
    test('stays when its share stops, and later shares go as ever', () async {
      final first = await publish('first');
      await negotiate(room);
      await publish('cam', source: lk.TrackSource.camera);
      await negotiate(room);
      await me.removePublishedTrack(first.sid);
      await negotiate(room);
      expect(native.cutOff, isFalse, reason: 'nobody would get the camera');
      for (var n = 0; n < 3; n++) {
        final share = await publish('share-$n');
        await negotiate(room);
        await me.removePublishedTrack(share.sid);
        await negotiate(room);
      }
      expect(native.live.map((s) => s.track), [null, 'cam']);
      expect(native.cutOff, isFalse);
    });

    test('goes like any other when the data was there before it', () async {
      native.agreeOnData();
      final share = await publish('share');
      await negotiate(room);
      await me.removePublishedTrack(share.sid);
      expect(native.live, isEmpty);
      await negotiate(room);
      expect(native.cutOff, isFalse);
    });

    test('goes when no offer has named it yet', () async {
      final share = await publish('share');
      await me.removePublishedTrack(share.sid);
      expect(native.live, isEmpty);
    });

    test('stays when its track was replaced by another', () async {
      final camera = await publish('front', source: lk.TrackSource.camera);
      await negotiate(room);
      final sender = (camera.track! as lk.LocalVideoTrack).sender!;
      await sender.replaceTrack(_Track('back', 'video'));
      await negotiate(room);
      await me.removePublishedTrack(camera.sid);
      await negotiate(room);
      expect(native.cutOff, isFalse);
    });

    test('stays when it is taken off before its offer is agreed on', () async {
      final pc = room.engine.publisher!.pc;
      final share = await publish('share');
      final offer = await pc.createOffer();
      await me.removePublishedTrack(share.sid);
      await pc.setLocalDescription(offer);
      await negotiate(room);
      expect(native.cutOff, isFalse);
    });

    test('stays when it is taken off while its offer is being made', () async {
      final pc = room.engine.publisher!.pc;
      final share = await publish('share');
      native.offerGate = Completer();
      final offering = pc.createOffer();
      await pumpEventQueue();
      await me.removePublishedTrack(share.sid);
      native.offerGate!.complete();
      await pc.setLocalDescription(await offering);
      await negotiate(room);
      expect(native.cutOff, isFalse);
    });

    test('is found on iOS and macOS too', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      native.goesByMid = true;
      final pc = room.engine.publisher!.pc;
      final share = await _add(pc, 'share');
      await negotiate(room);
      await _add(pc, 'cam');
      await pc.removeTrack(share.sender);
      await negotiate(room);
      expect(native.cutOff, isFalse);
    });

    test('stays in a browser, where only its track or mid tells it', () async {
      final browser = _Browser();
      final pc = FreeingPeerConnection(browser, web: true);
      final share = await _add(pc, 'share') as _Section;
      browser.offer = 'v=0\r\na=group:BUNDLE 0\r\n'
          'm=video 9 X 96\r\na=mid:0\r\na=msid:- share\r\n';
      await pc.createOffer();
      final again = await _add(pc, 'share') as _Section;
      await pc.removeTrack(share.sender);
      share.agreedMid = '0';
      await pc.createOffer();
      await pc.removeTrack(again.sender);
      expect((share.stops, again.stops), (0, 1));
    });
  });

  group('the section that carries the others', () {
    String offer(String bundle) => 'v=0\r\n$bundle'
        'm=audio 9 X 111\r\na=mid:0\r\na=msid:- mic\r\n'
        'm=application 9 X y\r\na=mid:1\r\n';

    test('is the first in the bundle, not in the list', () {
      expect(
        bundleCarrierOf(offer('a=group:BUNDLE 1 0\r\n')),
        (mid: '1', track: null),
      );
      expect(
        bundleCarrierOf(offer('a=group:BUNDLE 0 1\r\n')),
        (mid: '0', track: 'mic'),
      );
    });

    test('does not exist where each section has a transport of its own', () {
      expect(bundleCarrierOf(offer('')), isNull);
      expect(bundleCarrierOf(offer('a=group:BUNDLE\r\n')), isNull);
      expect(bundleCarrierOf(null), isNull);
    });
  });

  test('in a browser, where all senders share one id, only the empty one goes',
      () async {
    final browser = _Browser();
    final pc = FreeingPeerConnection(browser, web: true);
    final camera = await _add(pc, 'cam');
    final share = await _add(pc, 'share');
    await pc.removeTrack(share.sender);
    expect((share as _Section).stops, 1);
    expect((camera as _Section).stops, 0);
  });
}
