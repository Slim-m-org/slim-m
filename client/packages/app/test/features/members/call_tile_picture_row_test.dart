// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "A picture" among the call tile choices: choosing it without one asks for
/// it, with one shows the tile as a call draws it, and removing it is undoing
/// the choice. The banner is never touched.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/widgets/profile_look_rows.dart';
import 'package:slimm_app/src/features/messages/widgets/system_photo_picker.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import '../composer/composer_harness.dart' show FakePlatformFile, usePicker;

const _tokens = TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);
const _json = {'content-type': 'application/json'};
const _path = '/me/call-tile-picture';

final _gif = base64Decode(
  'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
);
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA'
  '60e6kgAAAABJRU5ErkJggg==',
);

/// Keeps what it is sent, as the real one does; [knows] is false for one older than the picture.
class _Server {
  _Server({this.knows = true, this.tile = 'banner', this.version});

  final bool knows;
  String tile;
  int? version;
  int refusal = 200;

  /// Holds an upload's answer back until completed.
  Completer<void>? gate;

  /// Holds back every read of the account after an upload, or refuses it.
  Completer<void>? readGate;
  int readRefusal = 200;
  final requests = <String>[];

  Future<http.Response> answer(http.Request request) async {
    final (method, path) = (request.method, request.url.path);
    if (method != 'GET') requests.add('$method $path');
    if (path == _path) {
      await gate?.future;
      if (refusal != 200) {
        return http.Response('{"error":"no"}', refusal, headers: _json);
      }
      version = method == 'POST' ? (version ?? 0) + 1 : null;
      tile = method == 'POST'
          ? 'picture'
          : tile == 'picture'
          ? 'banner'
          : tile;
      if (method == 'DELETE') return http.Response('', 204);
    } else if (path == '/me' && method == 'PATCH') {
      tile = (jsonDecode(request.body) as Map)['call_tile'] as String;
    } else if (path == '/users/self/call-tile-picture') {
      return http.Response.bytes(_gif, 200);
    } else if (path != '/me') {
      return http.Response('', 404);
    } else if (method == 'GET' && requests.isNotEmpty) {
      await readGate?.future;
      if (readRefusal != 200) {
        return http.Response('{"error":"no"}', readRefusal, headers: _json);
      }
    }
    final me = {
      'id': 'self',
      'username': 'ada',
      'display_name': 'Ada',
      'created_at': 0,
      'permissions': 0,
      'profile_color': 0,
      'call_tile': tile,
      if (knows) 'call_tile_picture_updated_at': version,
    };
    return http.Response(jsonEncode(me), 200, headers: _json);
  }
}

Future<void> _pump(
  WidgetTester tester,
  _Server server, {
  double width = 390,
  double textScale = 1,
}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        systemPhotoPickerAvailableProvider.overrideWithValue(false),
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
        mockApiOverride(server.answer),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(body: SingleChildScrollView(child: CallTileRow())),
      ),
    ),
  );
  await pumpFrames(tester, frames: 10);
}

/// Real time for the picked file's decode, then frames for what it did.
Future<void> _tap(WidgetTester tester, Finder what) =>
    tester.runAsync(() async {
      await tester.tap(what);
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await tester.pump(const Duration(milliseconds: 50));
      }
    });

final _choice = find.text('A picture');
final _preview = find.bySemanticsLabel('How your tile looks in a call');
final _change = find.bySemanticsLabel('Change your call tile picture');
final _remove = find.bySemanticsLabel('Remove your call tile picture');

void main() {
  testWidgets('choosing a picture without one asks for it and then shows it', (
    tester,
  ) async {
    usePicker(FakePlatformFile('a.gif', _gif));
    final server = _Server();
    await _pump(tester, server);
    expect(_preview, findsNothing);

    await _tap(tester, _choice);

    expect(server.requests, ['POST $_path']);
    expect(_preview, findsOne);
    expect(_change, findsOne);
  });

  testWidgets('a still is cropped first, and backing out changes nothing', (
    tester,
  ) async {
    usePicker(FakePlatformFile('a.png', _png));
    final server = _Server();
    await _pump(tester, server);

    await _tap(tester, _choice);
    expect(find.textContaining('A tile may cut off'), findsOne);
    await tester.tap(find.text('Cancel'));
    await pumpFrames(tester, frames: 10);

    expect(server.requests, isEmpty);
    expect(_preview, findsNothing);
  });

  testWidgets('a kept picture is chosen without asking again, and leaving it '
      'keeps it', (tester) async {
    usePicker(null, failure: StateError('nobody asked for a picture'));
    final server = _Server(version: 3);
    await _pump(tester, server);
    expect(_preview, findsNothing);

    await _tap(tester, _choice);
    expect(server.requests, ['PATCH /me']);
    expect(server.tile, 'picture');
    expect(_preview, findsOne);

    await _tap(tester, find.text('Plain'));
    expect(server.tile, 'plain');
    expect(server.version, 3);
    expect(_preview, findsNothing);
  });

  testWidgets('removing it goes back to the banner', (tester) async {
    final server = _Server(tile: 'picture', version: 3);
    await _pump(tester, server);

    await _tap(tester, _remove);
    expect(server.requests, isEmpty, reason: 'it asks first');
    await _tap(tester, find.text('Remove picture'));

    expect(server.requests, ['DELETE $_path']);
    expect(server.tile, 'banner');
    expect(_preview, findsNothing);
  });

  testWidgets('while it is on its way nothing else can be chosen', (
    tester,
  ) async {
    usePicker(FakePlatformFile('a.gif', _gif));
    final server = _Server()..gate = Completer();
    await _pump(tester, server);

    await _tap(tester, _choice);
    expect(find.text('Saving your picture.'), findsOne);
    await _tap(tester, find.text('Plain'));
    expect(server.requests, ['POST $_path']);

    await tester.runAsync(() async {
      server.gate!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await pumpFrames(tester, frames: 10);
    expect(find.text('Saving your picture.'), findsNothing);
    expect(_preview, findsOne);
  });

  testWidgets('it says it is saving until the picture is read back', (
    tester,
  ) async {
    usePicker(FakePlatformFile('a.gif', _gif));
    final server = _Server()..readGate = Completer();
    await _pump(tester, server);

    await _tap(tester, _choice);
    expect(server.requests, ['POST $_path']);
    expect(find.text('Saving your picture.'), findsOne);

    await tester.runAsync(() async {
      server.readGate!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await pumpFrames(tester, frames: 10);
    expect(find.text('Saving your picture.'), findsNothing);
    expect(_preview, findsOne);
  });

  testWidgets('a re-read that fails is said, not swallowed', (tester) async {
    usePicker(FakePlatformFile('a.gif', _gif));
    final server = _Server()..readRefusal = 403;
    await _pump(tester, server);

    await _tap(tester, _choice);

    expect(find.textContaining('which is saved'), findsOne);
  });

  testWidgets('a refused upload says so and leaves the choice', (tester) async {
    usePicker(FakePlatformFile('a.gif', _gif));
    final server = _Server()..refusal = 403;
    await _pump(tester, server);

    await _tap(tester, _choice);

    expect(
      find.textContaining('Could not upload the call tile picture'),
      findsOne,
    );
    expect(_preview, findsNothing);
  });

  testWidgets('an older server is not offered the choice', (tester) async {
    await _pump(tester, _Server(knows: false));
    expect(find.text('Your banner'), findsOne);
    expect(_choice, findsNothing);
  });

  for (final (width, scale) in const [
    (390.0, 1.0),
    (320.0, 2.0),
    (1000.0, 1.0),
  ]) {
    testWidgets('the tile and its buttons fit at $width and text x$scale', (
      tester,
    ) async {
      await _pump(
        tester,
        _Server(tile: 'picture', version: 1),
        width: width,
        textScale: scale,
      );
      final tile = tester.getRect(_preview);
      expect(tile.width / tile.height, moreOrLessEquals(1.6, epsilon: 0.01));
      final screen = Offset.zero & Size(width, 900);
      for (final button in [_change, _remove]) {
        final box = tester.getRect(button);
        expect(screen.expandToInclude(box), screen);
        expect(box.overlaps(tile), isFalse);
      }
      expect(tester.takeException(), isNull);
    });
  }
}
