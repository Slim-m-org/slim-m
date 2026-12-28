// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:io';

import 'package:slimm_api/src/action_name.dart';
import 'package:test/test.dart';

void main() {
  test('an id, a code, an emoji and a name are all left out', () {
    expect(
      actionName('POST', '/channels/0192a1/messages?x=1'),
      'POST /channels/{}/messages',
    );
    expect(
      actionName('PUT', '/messages/0192a1/reactions/%F0%9F%91%8D'),
      'PUT /messages/{}/reactions/{}',
    );
    expect(actionName('POST', '/invites/sunnyday/redeem'),
        'POST /invites/{}/redeem');
    expect(actionName('DELETE', '/webhooks/nia-smith'), 'DELETE /webhooks/{}');
  });

  test('reads and the requests that repeat on their own are not steps', () {
    expect(actionName('GET', '/channels'), isNull);
    expect(actionName('PUT', '/channels/1/read'), isNull);
    expect(actionName('POST', '/channels/1/voice/heartbeat'), isNull);
    expect(actionName('POST', '/sync'), isNull);
    expect(actionName('POST', '/identity/proof'), isNull);
    expect(actionName('POST', '/debug-logs'), isNull);
    expect(actionName('POST', '/channels/1/voice/token'),
        'POST /channels/{}/voice/token');
  });

  test('the fixed segments are exactly the contract\'s', () {
    final paths = File('../../../schema/openapi.yaml')
        .readAsLinesSync()
        .skipWhile((l) => l != 'paths:')
        .skip(1)
        .takeWhile((l) => l.isEmpty || l.startsWith(' ') || l.startsWith('#'))
        .where((l) => RegExp(r'^  /\S*:$').hasMatch(l));
    final fixed = {
      for (final line in paths)
        for (final s in line.trim().replaceAll(':', '').split('/'))
          if (s.isNotEmpty && !s.startsWith('{')) s,
    };
    expect(fixedPathSegments, fixed);
  });
}
