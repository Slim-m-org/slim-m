// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A Space met and never signed in to stays one across a restart, though its
/// key was pinned by then.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/auth/providers/first_contact.dart';
import 'package:slimm_app/src/features/auth/providers/own_server.dart';
import 'package:slimm_app/src/features/auth/providers/server_identity_proof.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/web_session.dart';
import 'package:slimm_platform/platform.dart' show KeyStore;
import 'package:slimm_platform/testing.dart';

import '../accounts/account_host_harness.dart';

final _space = Uri.parse('https://chat.example');

ProviderContainer _page(KeyStore keys) {
  final client = MockClient(
    (_) async =>
        http.Response('{"name":"slim-m","version":"1","protocol":1}', 200),
  );
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(keys),
      webPageProvider.overrideWithValue(_space),
      probeApiProvider.overrideWithValue(
        (baseUrl) => SlimmApi(baseUrl: baseUrl, httpClient: client),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

bool _isNew(ProviderContainer container) => container
    .read(firstContactServersProvider)
    .contains(identityHandleFor(_space));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a reload of the Space\'s own page', () async {
    final keys = InMemoryKeyStore();
    await adoptPageServer(_page(keys));
    // The failed try pinned the key.
    await keys.put(identityHandleFor(_space), 'key');

    final again = _page(keys);
    await adoptPageServer(again);
    expect(_isNew(again), isTrue);
  });

  test(
    'a signed-out install, which has a key and no mark, stays known',
    () async {
      final keys = InMemoryKeyStore();
      await keys.put(identityHandleFor(_space), 'key');
      final container = _page(keys);
      await adoptPageServer(container);
      expect(_isNew(container), isFalse);
    },
  );

  test('a launch that restores the filed account', () async {
    final keys = InMemoryKeyStore();
    await keys.put(identityHandleFor(_space), 'key');
    await keys.put(firstContactMarkFor(_space), '1');
    final harness = AccountHarness(keys: keys);
    addTearDown(harness.dispose);
    await harness.seed('$_space', active: true);
    await harness.boot();
    expect(_isNew(harness.host.active!.container), isTrue);
  });

  test('the official Space, opened from the list and never joined', () async {
    final harness = AccountHarness();
    addTearDown(harness.dispose);
    await harness.seed('https://first.example', user: 'u', active: true);
    await harness.boot();
    await goToOfficialSpace(harness.host, _space);
    expect(_isNew(harness.host.active!.container), isTrue);
  });

  test('signing in ends it', () async {
    final keys = InMemoryKeyStore();
    final container = _page(keys);
    final met = container.read(firstContactServersProvider.notifier);
    await noteFirstContact(met, keys, _space);
    await endFirstContact(met, keys, _space);
    expect(_isNew(container), isFalse);
    expect(await keys.read(firstContactMarkFor(_space)), isNull);
  });

  test('a Space that never got a key stays known after a sign-in', () async {
    final keys = InMemoryKeyStore();
    final container = _page(keys);
    final met = container.read(firstContactServersProvider.notifier);
    await noteFirstContact(met, keys, _space);
    await endFirstContact(met, keys, _space);

    final again = _page(keys);
    await adoptPageServer(again);
    expect(_isNew(again), isFalse);
    await noteFirstContact(
      again.read(firstContactServersProvider.notifier),
      keys,
      _space,
    );
    expect(_isNew(again), isFalse);
  });

  test('a key store that fails stops nothing', () async {
    final keys = _Broken();
    final container = _page(keys);
    final met = container.read(firstContactServersProvider.notifier);
    await noteFirstContact(met, keys, _space);
    expect(_isNew(container), isTrue);
    await recallFirstContact(met, keys, _space);
    await endFirstContact(met, keys, _space);
    expect(_isNew(container), isFalse);
  });
}

class _Broken extends InMemoryKeyStore {
  @override
  Future<String> put(String name, String secret) async =>
      throw StateError('locked');

  @override
  Future<String?> read(String handle) async => throw StateError('locked');

  @override
  Future<void> delete(String handle) async => throw StateError('locked');
}
