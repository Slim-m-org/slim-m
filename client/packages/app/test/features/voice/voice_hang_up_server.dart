// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A server and a session for the suites about who may bring a call back: the server's word is a
/// flag, and each step of a join can be held open so a hang-up lands in the middle of it.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

class CallServer {
  /// The person hung up, or took the call, on another device: an unasked join is refused.
  bool overElsewhere = false;

  /// A server from before the check: it grants whatever is asked and vouches for nothing.
  bool old = false;

  /// Whether the room lists this account on this device; nobody at all when false.
  bool listsThisDevice = false;

  bool heartbeatsFail = false;
  Completer<void>? holdRoster;
  Completer<void>? holdToken;
  Completer<void>? holdBeat;

  /// The token asks and goodbyes, in the order they reached the server.
  final log = <String>[];

  final tokenAsks = <Map<String, String>>[];
  final goodbyes = <Map<String, String>>[];

  late final http.Client client = MockClient((request) async {
    final path = request.url.path;
    if (path.endsWith('/voice/heartbeat')) {
      final failed = heartbeatsFail && request.method == 'POST';
      if (request.method == 'POST') await holdBeat?.future;
      if (request.method == 'DELETE') {
        log.add('goodbye');
        goodbyes.add(request.url.queryParameters);
      }
      return http.Response('', failed ? 503 : 204);
    }
    if (path.endsWith('/voice/roster')) {
      await holdRoster?.future;
      final me = listsThisDevice
          ? '{"user_id":"${tokens.userId}","display_name":"Me",'
                '"this_device":true}'
          : '';
      return _json('{"participants":[$me],"call_age_ms":null}');
    }
    final notice = noticeNotOwed(request);
    if (notice != null) return notice;
    if (!path.endsWith('/voice/token')) return http.Response('{}', 404);
    final query = request.url.queryParameters;
    tokenAsks.add(query);
    log.add('token');
    await holdToken?.future;
    final unasked = ['automatic', 'moved', 'waited_ms'].any(query.containsKey);
    if (!old && overElsewhere && unasked) {
      return _json(
        '{"error":"this account is on a call on another device",'
        '"code":"on_call_elsewhere"}',
        409,
      );
    }
    return _json(
      jsonEncode({
        'url': 'wss://sfu.example.com',
        'room': 'channel-1',
        'token': 'jwt',
        'expires_at': 0,
        'can_publish': true,
        if (!old && query['automatic'] == 'true') 'comeback_checked': true,
      }),
    );
  });

  static http.Response _json(String body, [int status = 200]) => http.Response(
    body,
    status,
    headers: {'content-type': 'application/json'},
  );
}

/// Aborts a connect that a leave overtook, as the real session does.
class CallSession extends FakeSession {
  int joins = 0;
  int _leaves = 0;
  Completer<void>? holdConnect;

  /// Whether the latest join is still up: nothing left the room since.
  bool inRoom = false;

  @override
  Future<void> join({
    required String url,
    required String token,
    bool microphoneEnabled = true,
    bool cameraEnabled = false,
    bool canPublish = true,
    CallAudioPlan audio = CallAudioPlan.standard,
  }) async {
    joins++;
    inRoom = true;
    final leavesAtAsk = _leaves;
    lastDisconnect = null;
    await holdConnect?.future;
    if (leavesAtAsk != _leaves) return;
    await super.join(
      url: url,
      token: token,
      microphoneEnabled: microphoneEnabled,
      cameraEnabled: cameraEnabled,
    );
    emitState(VoiceSessionState.connected);
  }

  @override
  Future<void> leave() {
    _leaves++;
    inRoom = false;
    return super.leave();
  }
}
