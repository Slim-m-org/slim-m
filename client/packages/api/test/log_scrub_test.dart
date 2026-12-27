// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a log line may say about where a request went.
library;

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

void main() {
  test('addresses, queries and home folders are removed', () {
    const cases = {
      'ClientException: refused, uri=http://host.example/search?q=hello':
          'host',
      'GET /search?q=hello failed': 'hello',
      'GET /invites/AbC123/check got no answer': 'AbC123',
      'see https://host.example/private/page?x=1': 'private',
      'Connection refused, address = host.example, port = 443': 'host.example',
      "Failed host lookup: 'host.example'": 'host.example',
      r'minidump: C:\Users\Jane Doe\AppData\x.dmp': 'Jane',
      "Cannot open file, path = '/data/user/0/holiday.jpg' (OS Error)":
          'holiday',
      '/home/jane/Pictures': 'jane',
      'candidate 192.168.1.20 failed': '192.168',
    };
    for (final MapEntry(:key, :value) in cases.entries) {
      expect(redactText(key), isNot(contains(value)), reason: key);
    }
  });

  test('what a stack trace and a version need is kept', () {
    expect(
      redactText('at https://host.example/main.dart.js:12:34'),
      contains('/main.dart.js:12:34'),
    );
    const kept = 'package:slimm_app/main.dart 12:3 driver 32.0.15.6094 0.169.0';
    expect(redactText(kept), kept);
    expect(
      redactText('GET /channels/abc/messages failed'),
      'GET /channels/{}/messages failed',
    );
  });

  test('an error is worded without its address or the text it read', () {
    final dropped = http.ClientException(
      'Connection closed',
      Uri.parse('http://host.example/search?q=hello'),
    );
    expect(wordError(dropped), 'ClientException: Connection closed');
    expect(
      wordError(const FormatException('Unexpected character', 'hello')),
      'FormatException: Unexpected character',
    );
  });

  test('a marked name is left out of whatever is logged later', () {
    final name = notForLog('Zed Example');
    expect(name, 'Zed Example');
    expect(redactText('Could not ban $name'), 'Could not ban [redacted]');
  });
}
