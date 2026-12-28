// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A member the server put out of an encrypted call by mistake gets back in once, or leaves; and a goodbye ends its own call only.
library;

import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/voice/providers/call_encryption_state.dart';
import 'package:slimm_app/src/features/voice/providers/voice_call_heartbeat.dart';
import 'package:slimm_rtc/rtc.dart';

import 'support/encrypted_call_lab.dart';

http.Response _json(int status, Object body) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

final _notInCall = _json(403, {
  'error': 'join the call first',
  'code': 'not_in_call',
});

void main() {
  final lab = EncryptedCallLab();

  int tokens() => lab.to('POST', '/token').length;
  int cards() => lab.to('PUT', '/card').length;

  bool isBeat(http.Request request) =>
      request.method == 'POST' && request.url.path.endsWith('/voice/heartbeat');

  /// In a call whose server put this app out; a new token helps when [forgives].
  void putOut(
    FakeAsync async, {
    required bool Function(http.Request) refuses,
    bool forgives = true,
  }) {
    lab.start(async);
    lab.join(async);
    var isOut = true;
    var isKnown = false;
    lab.instead = (request) {
      if (request.url.path.endsWith('/token')) {
        isOut = !forgives;
        return null;
      }
      if (isOut && refuses(request)) return _notInCall;
      if (request.url.path.endsWith('/card')) isKnown = true;
      if (!isBeat(request)) return null;
      return _json(200, {
        'known': isKnown,
        'replaced': false,
        'complete': true,
        'numbers': <Object>[],
      });
    };
  }

  void expectLeft() {
    expect(lab.session.leaveCalls, 1);
    expect(lab.controller.state.state, VoiceSessionState.failed);
    expect(lab.controller.state.error, contains('did not let this app'));
    expect(lab.shown().phase, CallEncryptionPhase.notPossible);
  }

  lab.run('a refused heartbeat: one new token, a beat, and the card again', (
    async,
  ) {
    putOut(async, refuses: isBeat);
    async.elapse(const Duration(minutes: 3));
    expect(tokens(), 2);
    expect(
      lab.to('POST', '/token').last.url.queryParameters,
      containsPair('automatic', 'true'),
    );
    expect(cards(), 2);
    expect(lab.session.leaveCalls, 0);
    expect(lab.shown().phase, CallEncryptionPhase.encrypted);
  });

  lab.run('a refused card is brought again after one new token', (async) {
    putOut(
      async,
      refuses: (request) =>
          request.url.path.endsWith('/card') && request.method == 'PUT',
    );
    async.elapse(const Duration(minutes: 3));
    expect(tokens(), 2);
    expect(cards(), 3);
    expect(lab.session.leaveCalls, 0);
  });

  lab.run('refused again with the new token, the call is left', (async) {
    putOut(async, refuses: isBeat, forgives: false);
    async.elapse(const Duration(minutes: 3));
    expect(tokens(), 2);
    expectLeft();
  });

  lab.run('refused a new token, the call is left', (async) {
    lab.start(async);
    lab.join(async);
    lab.instead = (request) => isBeat(request)
        ? _notInCall
        : request.url.path.endsWith('/token')
        ? _json(403, {'error': 'no'})
        : null;
    async.elapse(const Duration(minutes: 3));
    expect(tokens(), 2);
    expectLeft();
  });

  lab.run('a new token for a normal call is never taken for this one', (async) {
    putOut(async, refuses: isBeat);
    lab.call = {'call_id': callId, 'encrypted': false, 'normal_because': 'app'};
    async.elapse(const Duration(minutes: 3));
    expect(lab.shown().phase, CallEncryptionPhase.askFirst);
    expect(lab.session.state, isNot(VoiceSessionState.connected));
  });

  lab.run('a goodbye that waited names the card of the call it ends', (async) {
    lab.start(async);
    final onTheWay = Completer<void>();
    lab.instead = (request) async {
      if (isBeat(request)) await onTheWay.future;
      return null;
    };
    lab.join(async);
    final first = lab
        .to('POST', '/heartbeat')
        .single
        .url
        .queryParameters['card_id'];
    unawaited(lab.controller.leave());
    async.flushMicrotasks();
    lab.join(async);
    async.elapse(VoiceCallHeartbeat.forgetWait);
    final beats = lab.to('POST', '/heartbeat');
    expect(beats.last.url.queryParameters['card_id'], isNot(first));
    expect(
      lab.to('DELETE', '/heartbeat').single.url.queryParameters['card_id'],
      first,
    );
    onTheWay.complete();
  });
}
