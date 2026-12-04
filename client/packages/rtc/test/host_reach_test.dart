// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/src/host_reach_io.dart';

const _wait = Duration(seconds: 2);

void main() {
  test('a host that accepts the connect is reachable', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final accepted = server.first;

    final url = Uri.parse('ws://127.0.0.1:${server.port}');
    expect(await canReachHost(url, _wait), isTrue);
    (await accepted).destroy();
  });

  test('a host that refuses the connect is not', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    await server.close();

    expect(
        await canReachHost(Uri.parse('wss://127.0.0.1:$port'), _wait), isFalse);
  });

  test('a url with no host is not reachable', () async {
    expect(await canReachHost(Uri.parse('/rtc'), _wait), isFalse);
  });

  test('the port is the url own, else the scheme default', () {
    expect(hostPort(Uri.parse('wss://lk.example')), 443);
    expect(hostPort(Uri.parse('https://lk.example')), 443);
    expect(hostPort(Uri.parse('ws://lk.example')), 80);
    expect(hostPort(Uri.parse('wss://lk.example:7880')), 7880);
  });
}
