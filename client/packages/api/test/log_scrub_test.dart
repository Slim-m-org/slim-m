// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a log line may say about where a request went.
library;

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_api/src/logging/log_scrub.dart';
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

  test('invite links, hosts, whole paths and bare addresses are removed', () {
    const cases = {
      'open slimm://invite/AbC123 failed': 'AbC123',
      'no route for invite/AbC123': 'AbC123',
      'HandshakeException, host: home.example, port: 443': 'home.example',
      'Hostname mismatch home.example': 'home.example',
      'cannot read /home/nia/Downloads/divorce papers.pdf': 'papers',
      r'cannot read D:\Private\x.pdf': 'Private',
      'cannot read /run/media/nia/stick/x.pdf': 'stick',
      r'cannot read \\server\share\x.pdf': 'share',
      'see https://[2001:db8::7]:8443/private': '2001',
      'candidate 2001:db8::7 failed': 'db8',
      'candidate fe80:0:0:0:1c2d:3e4f:5a6b:7c8d failed': '1c2d',
    };
    for (final MapEntry(:key, :value) in cases.entries) {
      expect(redactText(key), isNot(contains(value)), reason: key);
    }
    const kept = '12:34:56 package:slimm_data/data/x.dart:12:3 Foo::bar';
    expect(redactText(kept), kept);
  });

  test('a rejected argument is named without its value', () {
    expect(
      wordError(ArgumentError.value('typed words', 'text', 'too long')),
      isNot(contains('typed words')),
    );
    expect(wordError(RangeError.range(9, 0, 3)), contains('9'));
  });

  group('a second scrub, now with the stack below the error', () {
    const stack = '#0 send (package:slimm_app/send.dart:12:3)\n#1 main';
    for (final (name, error) in [
      ('a database error', 'SqliteException(19): no, parameters: zz, words'),
      ('platform details', 'PlatformException(c, m, zz words, null)'),
      (
        'a comma in the message',
        'PlatformException(c, m, zz words, null, null)'
      ),
      ('a message of two lines', 'PlatformException(c, m\nn, zz words, null)'),
    ]) {
      test('$name keeps the stack and hides the value', () {
        final twice = scrubAddresses('${scrubAddresses(error)}\n$stack');
        expect(twice, endsWith(stack));
        expect(twice, isNot(contains('zz')));
      });
    }
  });

  test('a call that does not exist keeps its name, not its values', () {
    final text = scrubAddresses("NoSuchMethodError: 'foo'\n"
        'Receiver: "zz words\nmore zz"\nTried calling: foo("zz arg")');
    expect(text, contains('Tried calling: foo('));
    expect(text, isNot(contains('zz')));
  });

  test('a file in a home folder under /var is hidden', () {
    expect(scrubAddresses('open /var/home/zz/a.pdf'), isNot(contains('zz')));
  });
}
