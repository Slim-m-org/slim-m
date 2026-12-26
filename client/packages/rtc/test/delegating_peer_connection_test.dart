// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A wrapped connection asks for the same offers and answers as a bare one.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:slimm_rtc/src/delegating_peer_connection.dart';

class _Recording implements rtc.RTCPeerConnection {
  final asked = <Map<String, dynamic>?>[];

  @override
  Future<rtc.RTCSessionDescription> createOffer(
      [Map<String, dynamic>? constraints]) async {
    asked.add(constraints);
    return rtc.RTCSessionDescription('', 'offer');
  }

  @override
  Future<rtc.RTCSessionDescription> createAnswer(
      [Map<String, dynamic>? constraints]) async {
    asked.add(constraints);
    return rtc.RTCSessionDescription('', 'answer');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('constraints nobody gave stay the plugin default', () async {
    final inner = _Recording();
    final wrapped = DelegatingPeerConnection(inner);
    await wrapped.createOffer();
    await wrapped.createAnswer();
    await wrapped.createOffer({'iceRestart': true});
    await wrapped.createAnswer(const {});
    expect(inner.asked, [
      null,
      null,
      {'iceRestart': true},
      <String, dynamic>{},
    ]);
  });
}
