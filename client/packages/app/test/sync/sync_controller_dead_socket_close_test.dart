// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A reconnect whose old socket never finishes closing, or throws on close, must still reach live.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../support/sync_harness.dart';
import '../support/sync_live_rig.dart';

enum _Close { hangs, throws }

class _DeadSink implements WebSocketSink {
  _DeadSink(this.mode, this.onFrame);
  final _Close mode;
  final void Function(String frame) onFrame;
  bool closeRequested = false;

  @override
  void add(Object? data) => onFrame(data! as String);
  @override
  void addError(Object error, [StackTrace? stackTrace]) {}
  @override
  Future<void> addStream(Stream<dynamic> stream) async {}
  @override
  Future<void> close([int? closeCode, String? closeReason]) {
    closeRequested = true;
    if (mode == _Close.throws) throw StateError('close blew up');
    return Completer<void>().future;
  }

  @override
  Future<void> get done => Completer<void>().future;
}

class _DeadChannel implements WebSocketChannel {
  _DeadChannel(_Close mode) {
    sink = _DeadSink(mode, (frame) {
      if ((jsonDecode(frame) as Map)['type'] == 'hello') {
        _frames.add(
          jsonEncode({'type': 'hello', 'protocol': api.protocolVersion}),
        );
      }
    });
  }
  final _frames = StreamController<dynamic>();
  @override
  late final _DeadSink sink;
  @override
  Stream<dynamic> get stream => _frames.stream;
  @override
  Future<void> get ready => Future.value();
  @override
  String? get protocol => null;
  @override
  int? get closeCode => null;
  @override
  String? get closeReason => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The first socket is a dead one; every later one is the harness's real server.
class _FirstSocketDeadApi extends api.SlimmApi {
  _FirstSocketDeadApi(
    this.dead, {
    required super.baseUrl,
    required super.session,
    required super.httpClient,
  });
  final _DeadChannel dead;
  var _opened = 0;

  @override
  WebSocketChannel openWebSocket(Uri url) =>
      _opened++ == 0 ? dead : super.openWebSocket(url);
}

Future<SyncLiveRig> _liveOver(_DeadChannel dead) async {
  late SyncLiveRig rig;
  rig = await SyncLiveRig.build(
    (router) => router.on(
      'POST',
      '/sync',
      (_) => jsonResponse({
        'scopes': [
          {
            'channel_id': 'c1',
            'messages': <dynamic>[],
            'has_more': false,
            'reset': false,
          },
        ],
      }),
    ),
    seeded: const [],
    overrides: [
      apiProvider.overrideWith((ref) {
        final client = _FirstSocketDeadApi(
          dead,
          baseUrl: rig.server.baseUrl,
          session: ref.watch(sessionProvider),
          httpClient: rig.router.build(),
        );
        ref.onDispose(client.close);
        return client;
      }),
    ],
  );
  rig.signIn();
  await rig.waitFor(() => rig.status == SyncStatus.live);
  return rig;
}

Future<void> _reconnectOver(_Close mode) async {
  final dead = _DeadChannel(mode);
  final rig = await _liveOver(dead);

  final controller = rig.container.read(syncControllerProvider.notifier);
  await controller.start().timeout(
    const Duration(seconds: 10),
    onTimeout: () => fail('start() waited on the dead socket'),
  );

  expect(dead.sink.closeRequested, isTrue);
  expect(rig.status, SyncStatus.live);
}

void main() {
  test('a sign-out clears at once and leaves the next sign-in live while the '
      'old socket is still closing', () async {
    final rig = await _liveOver(_DeadChannel(_Close.hangs));
    final container = rig.container;
    container
        .read(messageExtrasProvider.notifier)
        .applyLocalReactionToggle('m1', 'x', true);
    container.read(sessionProvider)
      ..clear()
      ..set(
        const api.TokenPair(
          userId: 'carol',
          accessToken: 'access',
          refreshToken: 'refresh',
          accessExpiresAt: 0,
        ),
      );
    await pumpEventQueue(times: 1);
    expect(container.read(messageExtrasProvider), isEmpty);

    await rig.waitFor(() => rig.status == SyncStatus.live);
    final later = <SyncStatus>[];
    container.listen(syncControllerProvider, (_, next) => later.add(next));
    // Past the two seconds a socket is given to close.
    await Future<void>.delayed(const Duration(milliseconds: 2300));
    expect(later, isEmpty);
    expect(container.read(initialSyncCompleteProvider), isTrue);
  });

  test(
    'a reconnect over a socket that never finishes closing reaches live',
    () => _reconnectOver(_Close.hangs),
  );

  test(
    'a reconnect over a socket whose close throws reaches live',
    () => _reconnectOver(_Close.throws),
  );
}
