// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A web page served by a slim-m server picks that Space; any other page, and every native app, picks nothing.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/auth/providers/own_server.dart';
import 'package:slimm_app/src/features/auth/widgets/server_identity_confirmation.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/web_session.dart';
import 'package:slimm_platform/testing.dart';

final _asked = <Uri>[];

ProviderContainer _container(
  Uri? page, {
  int status = 200,
  String body = '{"name":"slim-m","version":"1","protocol":1}',
}) {
  _asked.clear();
  final client = MockClient((request) async {
    _asked.add(request.url);
    return http.Response.bytes(utf8.encode(body), status);
  });
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      webPageProvider.overrideWithValue(page),
      probeApiProvider.overrideWithValue(
        (baseUrl) => SlimmApi(baseUrl: baseUrl, httpClient: client),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  test('a page served by a Space picks it, met for the first time', () async {
    final container = _container(Uri.parse('https://chat.example/app/#/x'));
    await adoptPageServer(container);
    final chosen = container.read(chosenServerProvider);
    expect(chosen.toString(), 'https://chat.example');
    expect(_asked.single.path, '/version');
    expect(container.read(firstContactServersProvider), hasLength(1));
  });

  for (final (what, status, body) in [
    ('nothing', 404, 'not found'),
    ('a web page', 200, '<!DOCTYPE html>'),
    ('another product', 200, '{"name":"other","version":"1","protocol":1}'),
  ]) {
    test('a page whose own address answers $what picks nothing', () async {
      final container = _container(
        Uri.parse('https://app.example.com/'),
        status: status,
        body: body,
      );
      await adoptPageServer(container);
      expect(container.read(chosenServerProvider), isNull);
    });
  }

  test('a native app asks nothing', () async {
    final container = _container(null);
    await adoptPageServer(container);
    expect(container.read(chosenServerProvider), isNull);
    expect(_asked, isEmpty);
  });

  test('a Space already chosen is kept', () async {
    final container = _container(Uri.parse('https://chat.example/'));
    final other = Uri.parse('https://other.example');
    container.read(chosenServerProvider.notifier).restore(other);
    await adoptPageServer(container);
    expect(container.read(chosenServerProvider), other);
    expect(_asked, isEmpty);
  });
}
