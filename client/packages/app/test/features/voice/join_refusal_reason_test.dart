// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A refused call join says the server's reason, and keeps its own sentence
/// for a server that gives none.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';

import 'voice_controller_harness.dart';

http.Client _refusing(Map<String, Object> body) {
  final base = voiceApi();
  return MockClient((request) async {
    if (request.url.path.endsWith('/voice/token')) {
      return http.Response(
        jsonEncode(body),
        403,
        headers: {'content-type': 'application/json'},
      );
    }
    return noticeNotOwed(request) ??
        await base.send(request).then(http.Response.fromStream);
  });
}

void main() {
  final harness = VoiceHarness();
  tearDown(harness.dispose);

  Future<String?> joinRefusedWith(Map<String, Object> body) async {
    final VoiceController controller = harness.controllerWith(
      FakeSession(),
      _refusing(body),
    );
    await controller.join('channel-1');
    return controller.state.error;
  }

  test('a reason is shown', () async {
    expect(
      await joinRefusedWith({'error': 'accept the rules first'}),
      'Could not join the call. Accept the rules first.',
    );
  });

  test('a timeout says how long', () async {
    final said = await joinRefusedWith({
      'error': 'you are timed out',
      'code': 'timed_out',
      'timed_out_until': DateTime.now().millisecondsSinceEpoch + 600000,
    });
    expect(said, startsWith('Could not join the call: you are timed out for'));
  });

  test('the bare refusal keeps the join sentence', () async {
    expect(
      await joinRefusedWith({'error': 'insufficient permissions'}),
      'You do not have permission to join this channel.',
    );
  });
}
