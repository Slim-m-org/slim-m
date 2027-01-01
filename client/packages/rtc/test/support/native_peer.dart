// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The native plugin's peer connections, as far as adding and removing senders goes.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// One media section's sender, which holds its encoders until it is stopped.
class NativeSender {
  NativeSender(this.id, this.kind, this.track);

  final String id;
  final String kind;
  String? track;
  bool stopped = false;
  String mid = '';
}

/// Answers the plugin's calls from a list of senders that behave as libwebrtc's do.
class NativePeers {
  final senders = <NativeSender>[];
  final calls = <String>[];

  /// On iOS and macOS a section goes by its mid, which is empty until an offer is set.
  bool goesByMid = false;

  /// The offer's sections in order, as last agreed on; null is the one for data.
  final sections = <NativeSender?>[];

  /// Whether the section that carried all others was closed, after which nothing is sent any more.
  bool cutOff = false;

  /// Holds the next offer until completed.
  Completer<void>? offerGate;

  /// What the microphone's track is called; livekit asks for it by this name.
  static const microphone = 'mic';

  /// Makes the next stop fail, as one does on a connection that has just closed.
  bool refusesToStop = false;

  List<NativeSender> get live => [
        for (final sender in senders)
          if (!sender.stopped) sender,
      ];

  /// Puts the section for data first, as an offer before anything is published does.
  void agreeOnData() => sections.add(null);

  /// The first track of a name gives its sender that name, and any later one gets its own.
  String _idFor(String? track) =>
      track == null || senders.any((s) => s.id == track)
          ? 's${senders.length}'
          : track;

  /// As libwebrtc writes it: closed sections leave the bundle, whose first one carries the rest.
  String _offer() {
    final all = _made = [
      ...sections,
      for (final sender in live)
        if (!sections.contains(sender)) sender,
    ];
    final closed = _madeClosed = {
      for (final sender in all.nonNulls)
        if (sender.stopped) sender,
    };
    return [
      'v=0',
      'o=- 1 2 IN IP4 127.0.0.1',
      's=-',
      't=0 0',
      [
        'a=group:BUNDLE',
        for (final (n, sender) in all.indexed)
          if (!closed.contains(sender)) '$n',
      ].join(' '),
      for (final (n, sender) in all.indexed) ...[
        if (sender == null)
          'm=application 9 UDP/DTLS/SCTP webrtc-datachannel'
        else
          'm=${sender.kind} ${closed.contains(sender) ? 0 : 9} UDP/TLS/RTP/SAVPF 96',
        'a=mid:$n',
        if (sender != null && !closed.contains(sender)) 'a=msid:- ${sender.id}',
      ],
      '',
    ].join('\r\n');
  }

  /// Takes the offer made last, whatever was stopped since.
  void _agree() {
    final carrier = sections.where((s) => !_closed.contains(s)).firstOrNull;
    cutOff |= _madeClosed.contains(carrier);
    sections
      ..clear()
      ..addAll(_made);
    _closed.addAll(_madeClosed);
    for (final (n, sender) in sections.indexed) {
      sender?.mid = '$n';
    }
  }

  List<NativeSender?> _made = [];
  Set<NativeSender> _madeClosed = {};

  /// Sections whose end was agreed on.
  final _closed = <NativeSender>{};

  void install() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('FlutterWebRTC.Method');
    messenger.setMockMethodCallHandler(channel, _answer);
    messenger.setMockMethodCallHandler(
      const MethodChannel('FlutterWebRTC/peerConnectionEventpc'),
      (_) async => null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  Map<String, dynamic> _sender(NativeSender s) => {
        'senderId': s.id,
        'ownsTrack': true,
        'track': s.track == null
            ? <String, Object>{}
            : {
                'id': s.track,
                'label': s.track,
                'kind': s.kind,
                'enabled': true,
              },
        'rtpParameters': {
          'transactionId': '',
          'rtcp': {'cname': '', 'reducedSize': false},
          'headerExtensions': <Object>[],
          'encodings': <Object>[],
          'codecs': <Object>[],
        },
      };

  Map<String, dynamic> _section(NativeSender sender) => {
        'transceiverId': goesByMid ? sender.mid : sender.id,
        'mid': sender.mid,
        'direction': sender.stopped ? 'stopped' : 'sendonly',
        'sender': _sender(sender),
        'receiver': {
          'receiverId': 'r${sender.id}',
          'rtpParameters': _sender(sender)['rtpParameters'],
          'track': {
            'id': 'r${sender.id}',
            'label': '',
            'kind': sender.kind,
            'enabled': true,
          },
        },
      };

  Future<Object?> _answer(MethodCall call) async {
    calls.add(call.method);
    final asked = call.arguments as Map<Object?, Object?>?;
    NativeSender byId(String key) =>
        senders.firstWhere((s) => s.id == asked![key]);
    switch (call.method) {
      case 'createPeerConnection':
        return {'peerConnectionId': 'pc'};
      case 'addTransceiver':
        final track = asked!['trackId'] as String?;
        final sender =
            NativeSender(_idFor(track), asked['mediaType']! as String, track);
        senders.add(sender);
        return _section(sender);
      case 'removeTrack':
        byId('senderId').track = null;
        return {'result': true};
      case 'getSenders':
        return {'senders': senders.map(_sender).toList()};
      case 'getTransceivers':
        if (goesByMid) return {'transceivers': senders.map(_section).toList()};
        // The desktop plugin's list cannot be read while it holds a stopped section.
        throw PlatformException(code: 'unreadable');
      case 'rtpTransceiverStop':
        if (refusesToStop) throw PlatformException(code: 'closed');
        final id = asked!['transceiverId'];
        senders.firstWhere((s) => (goesByMid ? s.mid : s.id) == id).stopped =
            true;
        return null;
      case 'setLocalDescription':
        _agree();
        return null;
      case 'getSignalingState':
        return {'state': 'stable'};
      case 'createOffer':
        final sdp = _offer();
        await offerGate?.future;
        return {'sdp': sdp, 'type': 'offer'};
      case 'getUserMedia':
        return {
          'streamId': 'stream',
          'audioTracks': [
            {
              'id': microphone,
              'label': microphone,
              'kind': 'audio',
              'enabled': true,
            },
          ],
          'videoTracks': <Object>[],
        };
      case 'getRtpReceiverCapabilities':
        // As on desktop, where livekit asks for "tracktype.video" when it adds a second codec.
        if (!const ['audio', 'video'].contains(asked!['kind'])) {
          throw PlatformException(code: 'getRtpSenderCapabilities');
        }
        return {
          'codecs': <Object>[],
          'headerExtensions': <Object>[],
          'fecMechanisms': <Object>[],
        };
      case 'rtpSenderSetParameters':
        return {'result': true};
      default:
        return null;
    }
  }
}
