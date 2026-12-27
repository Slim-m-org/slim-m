// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// `BlocksController` driven directly: how a failed load reads to the person
/// looking at the settings pane, and what a failed block does to the edits
/// made around it.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/providers/blocks_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_platform/testing.dart';
import '../../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

ProviderContainer _container(
  Future<http.Response> Function(http.Request) handler,
) {
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      mockApiOverride(handler),
    ],
  );
  addTearDown(container.dispose);
  container.listen(blocksProvider, (_, __) {});
  return container;
}

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

void main() {
  test('an unreachable server reads as a sentence, never the transport '
      'string', () async {
    final container = _container(
      (_) async => throw http.ClientException('Connection refused'),
    );

    await pumpEventQueue();

    final state = container.read(blocksProvider);
    expect(state.settled, isTrue);
    expect(
      state.error,
      'Could not load the block list: the server could not be reached.',
    );
  });

  test('a reply the client cannot parse reads as a fixed sentence', () async {
    final container = _container((_) async => _json({'not': 'a list'}));

    await pumpEventQueue();

    expect(
      container.read(blocksProvider).error,
      'Could not load the block list.',
    );
  });

  test('a block that fails undoes only itself, not the block made after '
      'it', () async {
    final slowFailure = Completer<http.Response>();
    final container = _container((request) async {
      if (request.method == 'GET') return _json(<String>[]);
      if (request.url.path == '/blocks/a') return slowFailure.future;
      return http.Response('', 204);
    });
    await pumpEventQueue();
    final controller = container.read(blocksProvider.notifier);

    final blockA = controller.block('a');
    await pumpEventQueue();
    await controller.block('b');
    expect(container.read(blocksProvider).ids, {'a', 'b'});

    slowFailure.complete(_json({'error': 'nope'}, 500));
    await expectLater(blockA, throwsA(isA<ApiException>()));

    expect(container.read(blocksProvider).ids, {
      'b',
    }, reason: 'b was confirmed by the server; a failing must not unblock it');
  });

  test('an unblock that fails puts the block back', () async {
    final container = _container((request) async {
      if (request.method == 'GET') return _json(['a']);
      return _json({'error': 'nope'}, 500);
    });
    await pumpEventQueue();

    await expectLater(
      container.read(blocksProvider.notifier).unblock('a'),
      throwsA(isA<ApiException>()),
    );

    expect(container.read(blocksProvider).ids, {'a'});
  });

  test('a block sent while a refresh is in flight survives the refresh '
      'answering without it', () async {
    final staleList = Completer<http.Response>();
    final blockReply = Completer<http.Response>();
    var gets = 0;
    final container = _container((request) async {
      if (request.method == 'GET') {
        return ++gets == 1 ? _json(<String>[]) : staleList.future;
      }
      return blockReply.future;
    });
    await pumpEventQueue();
    final controller = container.read(blocksProvider.notifier);

    final block = controller.block('a');
    final refresh = controller.refresh();
    await pumpEventQueue();
    blockReply.complete(http.Response('', 204));
    await block;
    staleList.complete(_json(<String>[]));
    await refresh;

    expect(container.read(blocksProvider).ids, {'a'});
  });

  test(
    'a later refresh drops a settled edit and takes the server list',
    () async {
      var listed = <String>[];
      final container = _container((request) async {
        if (request.method == 'GET') return _json(listed);
        return http.Response('', 204);
      });
      await pumpEventQueue();
      final controller = container.read(blocksProvider.notifier);

      await controller.block('a');
      listed = [];
      await controller.refresh();

      expect(container.read(blocksProvider).ids, isEmpty);
    },
  );

  group('the list kept on the device', () {
    const key = 'slimm.blocks.self';
    Future<List<String>?> kept() async =>
        (await SharedPreferences.getInstance()).getStringList(key);

    test('stands in while the server cannot be reached', () async {
      SharedPreferences.setMockInitialValues(const {
        key: ['a'],
      });
      final container = _container(
        (_) async => throw http.ClientException('Connection refused'),
      );
      await pumpEventQueue();
      final state = container.read(blocksProvider);
      expect(state.ids, {'a'});
      expect(state.known, isTrue);
      expect(state.error, isNotNull);
    });

    test('is there in the first frame once preferences are read', () async {
      SharedPreferences.setMockInitialValues(const {
        key: ['a'],
      });
      final container = ProviderContainer(
        overrides: [
          sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
          mockApiOverride((_) => Completer<http.Response>().future),
        ],
      );
      addTearDown(container.dispose);
      await container.read(preferencesProvider.future);
      expect(container.read(blocksProvider).ids, {'a'});
    });

    test('is not taken for an empty one when it was never read', () async {
      final container = _container((_) async => _json('no', 500));
      await pumpEventQueue();
      expect(container.read(blocksProvider).known, isFalse);
      expect(await kept(), isNull);
    });

    test('follows the server, a block and an unblock', () async {
      final container = _container(
        (request) async =>
            request.method == 'GET' ? _json(['a']) : http.Response('', 204),
      );
      await pumpEventQueue();
      expect(await kept(), ['a']);
      final controller = container.read(blocksProvider.notifier);
      await controller.block('b');
      await controller.unblock('a');
      await pumpEventQueue();
      expect(await kept(), ['b']);
    });

    test('goes with the account', () async {
      final container = _container((_) async => _json(['a']));
      await pumpEventQueue();
      expect(await kept(), ['a']);
      container.read(sessionProvider).set(null);
      await pumpEventQueue();
      expect(await kept(), isNull);
      expect(container.read(blocksProvider).known, isFalse);
    });
  });
}
