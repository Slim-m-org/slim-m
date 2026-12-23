// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who an invite preview trusts: a tap belongs to the person who made it, an
/// account counts only while signed in, and the real probe follows nothing.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/invite_preview.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_platform/testing.dart';

import '../accounts/account_host_harness.dart';

const _key = (origin: 'https://other.example', code: 'abc123');

api.TokenPair _session(String userId) => api.TokenPair(
  userId: userId,
  accessToken: 'a-$userId',
  refreshToken: 'r-$userId',
  accessExpiresAt: 0,
);

Override _probe(List<String> requests) => probeApiProvider.overrideWithValue(
  (baseUrl) => api.SlimmApi(
    baseUrl: baseUrl,
    unvouched: true,
    httpClient: MockClient((request) async {
      requests.add('${request.url}');
      return http.Response(jsonEncode({'usable': false}), 200);
    }),
  ),
);

/// Holds [key]'s providers alive the way a mounted card does.
void _watch(ProviderContainer container, InviteEmbedKey key) {
  addTearDown(container.listen(inviteMayLoadProvider(key), (_, _) {}).close);
  addTearDown(
    container
        .listen(invitePreviewProvider(key), (_, _) {}, onError: (_, _) {})
        .close,
  );
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  test('a tap does not outlive the person who made it', () async {
    final requests = <String>[];
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        serverUrlProvider.overrideWithValue(Uri.parse('https://home.example')),
        _probe(requests),
      ],
    );
    addTearDown(container.dispose);
    final session = container.read(sessionProvider)..set(_session('alice'));
    void tap() => container
        .read(shownInvitesProvider.notifier)
        .update((shown) => {...shown, _key});

    _watch(container, _key);
    tap();
    await _settle();
    expect(requests, hasLength(1));

    session.clear();
    await _settle();
    expect(container.read(inviteMayLoadProvider(_key)), isFalse);
    session.set(_session('bob'));
    await _settle();
    expect(container.read(inviteMayLoadProvider(_key)), isFalse);
    expect(requests, hasLength(1));

    tap();
    await _settle();
    expect(requests, hasLength(2), reason: 'the cached answer went too');
  });

  test('an account loads its server only while it is signed in', () async {
    final requests = <String>[];
    final harness = AccountHarness(extraOverrides: [_probe(requests)]);
    addTearDown(harness.dispose);
    await harness.seed('https://first.example', user: 'ann', active: true);
    await harness.seed('https://second.example', user: 'bob');
    await harness.seed('https://third.example');
    await harness.boot();
    final container = harness.host.active!.container;
    InviteEmbedKey keyFor(String host) =>
        (origin: 'https://$host', code: 'abc123');

    for (final host in ['second.example', 'third.example', 'other.example']) {
      _watch(container, keyFor(host));
    }
    await pumpEventQueueTimes();
    expect(requests, ['https://second.example/invites/abc123/check']);

    harness.host
        .runtimeFor('https://second.example')!
        .container
        .read(sessionProvider)
        .clear();
    await pumpEventQueueTimes();
    expect(
      container.read(inviteMayLoadProvider(keyFor('second.example'))),
      isFalse,
    );
  });

  test('the real probe client follows no redirect', () async {
    final paths = <String>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      paths.add(request.uri.path);
      request.response.statusCode = HttpStatus.found;
      request.response.headers.set('location', '/elsewhere');
      await request.response.close();
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final client = container.read(probeApiProvider)(
      Uri.parse('http://127.0.0.1:${server.port}'),
    );
    addTearDown(client.close);

    await expectLater(
      client.checkInvite('abc123'),
      throwsA(isA<api.ApiException>()),
    );
    await expectLater(
      client.fetchInviteIcon('abc123', maxBytes: 100),
      throwsA(isA<api.ApiException>()),
    );
    expect(paths, ['/invites/abc123/check', '/invites/abc123/icon']);
  });
}
