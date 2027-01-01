// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// WebRTC's encryption and a peer connection as tables, which write down in order what they were asked.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;

class _Any {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A key a test can read back.
Uint8List keyNamed(String name) => Uint8List.fromList(name.codeUnits);

class FakeCryptor extends _Any implements rtc.FrameCryptor {
  FakeCryptor(this.owner, this.name);

  final FakeCryptors owner;
  final String name;

  /// The receiver or sender it sits on.
  Object? target;

  @override
  dynamic Function(String participantId, rtc.FrameCryptorState state)?
      onFrameCryptorStateChanged;

  @override
  Future<bool> setKeyIndex(int index) async {
    owner.log.add('$name slot $index');
    return owner.takesSlots;
  }

  @override
  Future<bool> setEnabled(bool enabled) async {
    owner.log.add('$name on');
    return true;
  }

  @override
  Future<void> dispose() async {
    owner.log.add('$name gone');
    owner.live.remove(this);
  }

  void says(rtc.FrameCryptorState state, {String id = ''}) =>
      onFrameCryptorStateChanged!(id, state);
}

class _Keys extends _Any implements rtc.KeyProvider {
  _Keys(this.owner);

  final FakeCryptors owner;

  @override
  Future<bool> setKey({
    required String participantId,
    required int index,
    required Uint8List key,
  }) async {
    await owner.keyHold?.future;
    owner.log.add('key $participantId $index ${String.fromCharCodes(key)}');
    owner.slots[(participantId, index)] = String.fromCharCodes(key);
    return owner.takesKeys;
  }

  @override
  Future<void> dispose() async => owner.log.add('keys gone');
}

class FakeCryptors extends _Any implements rtc.FrameCryptorFactory {
  final log = <String>[];
  final live = <FakeCryptor>[];

  /// What each slot holds, by participant and slot.
  final slots = <(String, int), String>{};
  rtc.KeyProviderOptions? options;
  Completer<void>? hold;
  Completer<void>? keyHold;
  Object? failure;
  bool takesKeys = true;
  bool takesSlots = true;

  @override
  Future<rtc.KeyProvider> createDefaultKeyProvider(
    rtc.KeyProviderOptions options,
  ) async {
    this.options = options;
    return _Keys(this);
  }

  @override
  Future<rtc.FrameCryptor> createFrameCryptorForRtpSender({
    required String participantId,
    required rtc.RTCRtpSender sender,
    required rtc.Algorithm algorithm,
    required rtc.KeyProvider keyProvider,
  }) =>
      _make('send', sender);

  /// Looks the receiver up by its id, as every platform does: the first one with it is taken.
  @override
  Future<rtc.FrameCryptor> createFrameCryptorForRtpReceiver({
    required String participantId,
    required rtc.RTCRtpReceiver receiver,
    required rtc.Algorithm algorithm,
    required rtc.KeyProvider keyProvider,
  }) =>
      _make(
        'open $participantId',
        (receiver as FakeReceiver).owner.receiverWithId(receiver.receiverId),
      );

  Future<rtc.FrameCryptor> _make(String name, Object target) async {
    await hold?.future;
    if (failure case final failure?) throw failure;
    final made = FakeCryptor(this, name)..target = target;
    live.add(made);
    return made;
  }
}

class FakeSender extends _Any implements rtc.RTCRtpSender {
  FakeSender(this.log, this._track);

  final List<String> log;
  final rtc.MediaStreamTrack? _track;

  @override
  String get senderId => 'the same for all';
  @override
  rtc.MediaStreamTrack? get track => _track;
  @override
  Future<void> replaceTrack(rtc.MediaStreamTrack? track) async =>
      log.add('sends ${track?.id}');
}

class FakeReceiver extends _Any implements rtc.RTCRtpReceiver {
  FakeReceiver(this.owner, this.receiverId);

  final FakePeer owner;
  @override
  final String receiverId;
}

class FakeTrack extends _Any implements rtc.MediaStreamTrack {
  FakeTrack(this.id);
  @override
  final String id;
}

class _Stream extends _Any implements rtc.MediaStream {
  _Stream(this.id);
  @override
  final String id;
}

class FakeTransceiver extends _Any implements rtc.RTCRtpTransceiver {
  FakeTransceiver(this.log, {this.mid = '', this.track, this.received});

  final List<String> log;
  final rtc.MediaStreamTrack? track;
  final FakeReceiver? received;
  @override
  final String mid;
  @override
  late final rtc.RTCRtpSender sender = FakeSender(log, track);
  @override
  rtc.RTCRtpReceiver get receiver => received!;
  @override
  Future<void> stop() async => log.add('stopped');
}

/// Makes receivers from offers the way WebRTC does: a section's receiver keeps its first id.
class FakePeer extends _Any implements rtc.RTCPeerConnection {
  FakePeer(this.log);

  final List<String> log;
  final byMid = <String, FakeReceiver>{};
  final taken = <rtc.RTCSessionDescription>[];

  /// Names an event's section as phones do: the last one whose receiver has that id.
  bool get isPhone => defaultTargetPlatform == TargetPlatform.android;
  bool _hasClosedSection = false;

  @override
  dynamic Function(rtc.RTCTrackEvent event)? onTrack;

  FakeReceiver receiverWithId(String id) =>
      byMid.values.firstWhere((receiver) => receiver.receiverId == id);

  /// Computers cannot read the list while it holds a closed section.
  @override
  Future<List<rtc.RTCRtpTransceiver>> getTransceivers() async {
    if (_hasClosedSection && !isPhone) throw TypeError();
    return [
      for (final MapEntry(key: mid, value: receiver) in byMid.entries)
        FakeTransceiver(log, mid: mid, received: receiver),
    ];
  }

  @override
  Future<rtc.RTCRtpTransceiver> addTransceiver({
    rtc.MediaStreamTrack? track,
    rtc.RTCRtpMediaType? kind,
    rtc.RTCRtpTransceiverInit? init,
  }) async {
    log.add('added');
    return FakeTransceiver(log, track: track);
  }

  @override
  Future<bool> removeTrack(rtc.RTCRtpSender sender) async {
    log.add('taken off');
    return true;
  }

  @override
  Future<void> setLocalDescription(rtc.RTCSessionDescription sd) async =>
      log.add('agreed ${sd.type}');

  @override
  Future<void> setRemoteDescription(rtc.RTCSessionDescription sd) async {
    log.add('took ${sd.type}');
    taken.add(sd);
    if (sd.type != 'offer') return;
    for (final closed
        in RegExp(r'm=audio 0 [^]*?a=mid:(\S+)').allMatches(sd.sdp ?? '')) {
      byMid.remove(closed[1]);
      _hasClosedSection = true;
    }
    final section = RegExp(
      r'm=audio 9[^]*?a=mid:(\S+)\r\na=(sendonly|inactive)\r\n(?:a=(?:msid|ssrc:1 msid):(\S+) (\S+))?',
    );
    final playing = [
      for (final match in section.allMatches(sd.sdp ?? ''))
        if ((match[2], match[3], match[4])
            case ('sendonly', final stream?, final track?))
          (
            match[1]!,
            stream,
            byMid[match[1]!] ??= FakeReceiver(this, track),
          ),
    ];
    for (final (own, stream, receiver) in playing) {
      final mid = isPhone
          ? byMid.entries
              .lastWhere((e) => e.value.receiverId == receiver.receiverId)
              .key
          : own;
      onTrack!(
        rtc.RTCTrackEvent(
          receiver: receiver,
          streams: [_Stream(stream)],
          track: FakeTrack(receiver.receiverId),
          transceiver: FakeTransceiver(log, mid: mid, received: receiver),
        ),
      );
    }
  }

  @override
  Future<void> close() async => log.add('closing');
  @override
  Future<void> dispose() async => log.add('closed');
}

/// An offer that closes the section [mid] for good.
rtc.RTCSessionDescription closingOffer(String mid) => rtc.RTCSessionDescription(
      'v=0\r\nm=audio 0 X 111\r\na=mid:$mid\r\na=inactive\r\n',
      'offer',
    );

/// An offer of sound: by mid, whose track is there, as `PA_x|TR_y`; null for a section left empty.
rtc.RTCSessionDescription soundOffer(Map<String, String?> sections) =>
    rtc.RTCSessionDescription(
      [
        'v=0\r\n',
        for (final MapEntry(key: mid, value: stream) in sections.entries) ...[
          'm=audio 9 X 111\r\na=mid:$mid\r\n',
          if (stream == null)
            'a=inactive\r\n'
          else
            'a=sendonly\r\na=msid:$stream ${stream.split('|').last}\r\n',
        ],
      ].join(),
      'offer',
    );
