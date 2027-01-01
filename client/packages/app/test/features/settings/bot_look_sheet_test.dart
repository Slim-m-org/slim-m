// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot's picture and banner, changed from its row in the Bots pane, and how
/// an open card hears about it.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/widgets/profile_banner.dart';
import 'package:slimm_app/src/features/messages/widgets/system_photo_picker.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/bot_menu.dart';
import '../../support/fake_api.dart';
import '../composer/composer_harness.dart' show FakePlatformFile, usePicker;
import '../../support/space_screens.dart';

const _bot = 'bot-helper';

final _gif = base64Decode(
  'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
);

class _Server {
  final requests = <String>[];
  int? avatarAt;
  int? bannerAt;
  int? tileAt;

  /// The tile stands on something else, so only the bot list names the picture.
  bool tilePutAway = false;
  int refusal = 200;

  /// Holds a bot upload's answer back until completed.
  Completer<void>? gate;

  Map<String, Object?> get profile => {
    'id': _bot,
    'username': 'helper',
    'display_name': 'helper',
    'created_at': 0,
    'is_bot': true,
    'avatar_updated_at': avatarAt,
    'banner_updated_at': bannerAt,
    'call_tile_picture_updated_at': tilePutAway ? null : tileAt,
  };

  void _set(String path, int? at) => switch (path.split('/').last) {
    'banner' => bannerAt = at,
    'call-tile-picture' => tileAt = at,
    _ => avatarAt = at,
  };

  /// Whether the signed-in account is told that call tiles may have a picture.
  bool keepsTile = true;

  http.Response answer(http.Request request) {
    final path = request.url.path;
    requests.add('${request.method} $path');
    http.Response json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: const {'content-type': 'application/json'},
    );
    if (request.method == 'POST' && path.startsWith('/bots/$_bot/')) {
      if (refusal != 200) return json({'error': 'no'}, refusal);
      _set(path, 1);
      return json(profile);
    }
    if (request.method == 'DELETE') {
      _set(path, null);
      return http.Response('', 204);
    }
    if (path == '/me') {
      return json({
        'id': 'user-1',
        'username': 'root',
        'display_name': 'Root',
        'created_at': 0,
        'permissions': 0,
        if (keepsTile) 'call_tile_picture_updated_at': null,
      });
    }
    if (path == '/bots') {
      return json([
        {
          'user_id': _bot,
          'username': 'helper',
          'display_name': 'helper',
          'created_at': 0,
          'token_name': 'T',
          'role_id': 'role',
          'permissions': 0,
          'online': false,
          'call_tile_picture_updated_at': tileAt,
        },
      ]);
    }
    if (path == '/users') return json([profile]);
    if (path == '/users/$_bot') return json(profile);
    if (path.startsWith('/users/')) {
      return http.Response.bytes(_gif, 200);
    }
    return http.Response('[]', 200);
  }
}

Future<_Server> _pump(
  WidgetTester tester, {
  Widget home = const BotsScreen(),
  Stream<ServerEvent> events = const Stream.empty(),
  int? avatarAt,
  bool keepsTile = true,
  int? putAwayTile,
}) async {
  tester.view.physicalSize = const Size(900, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final server = _Server()
    ..avatarAt = avatarAt
    ..tileAt = putAwayTile
    ..tilePutAway = putAwayTile != null
    ..keepsTile = keepsTile;
  final container = ProviderContainer(
    overrides: [
      systemPhotoPickerAvailableProvider.overrideWithValue(false),
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      liveEventsProvider.overrideWithValue(events),
      sessionProvider.overrideWithValue(
        SessionStore(
          tokens: const TokenPair(
            userId: 'user-1',
            accessToken: 'access',
            refreshToken: 'refresh',
            accessExpiresAt: 0,
          ),
        ),
      ),
      mockApiOverride(
        withSpaceSettings((request) async {
          if (request.method == 'POST') await server.gate?.future;
          return server.answer(request);
        }),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: home,
      ),
    ),
  );
  await pumpFrames(tester);
  return server;
}

Future<void> _openSheet(WidgetTester tester) async {
  await openBotMenu(tester);
  await tester.tap(botMenuItem('Picture and banner'));
  await pumpFrames(tester);
}

/// Real time for the picked file's decode, then frames for what it did.
Future<void> _tapAndRun(WidgetTester tester, String label) async {
  await tester.runAsync(() async {
    await tester.tap(find.bySemanticsLabel(label));
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
      await tester.pump(const Duration(milliseconds: 50));
    }
  });
}

void main() {
  testWidgets('a banner added from the row goes to the bot and then offers '
      'its removal', (tester) async {
    usePicker(FakePlatformFile('a.gif', _gif));
    final server = await _pump(tester);
    await _openSheet(tester);
    expect(find.text("helper's pictures"), findsOneWidget);
    expect(find.textContaining('The last upload wins'), findsOneWidget);
    expect(find.bySemanticsLabel('Remove helper\'s banner'), findsNothing);

    await _tapAndRun(tester, 'Add helper\'s banner image');

    expect(server.requests, contains('POST /bots/$_bot/banner'));
    expect(server.requests, isNot(contains('POST /me/banner')));
    expect(find.bySemanticsLabel('Remove helper\'s banner'), findsOneWidget);

    await _tapAndRun(tester, 'Remove helper\'s banner');

    expect(server.requests, contains('DELETE /bots/$_bot/banner'));
    expect(find.bySemanticsLabel('Remove helper\'s banner'), findsNothing);
  });

  testWidgets('a bot\'s call tile has a picture of its own, where the server '
      'keeps one', (tester) async {
    usePicker(FakePlatformFile('a.gif', _gif));
    final server = await _pump(tester);
    await _openSheet(tester);

    await _tapAndRun(tester, 'Add helper\'s call tile picture');
    expect(server.requests, contains('POST /bots/$_bot/call-tile-picture'));
    expect(server.requests, isNot(contains('POST /bots/$_bot/banner')));

    await _tapAndRun(tester, 'Remove helper\'s call tile picture');
    await _tapAndRun(tester, 'Remove picture');
    expect(server.requests, contains('DELETE /bots/$_bot/call-tile-picture'));
  });

  testWidgets('a picture the bot put away is said to be out of use and can '
      'still be removed', (tester) async {
    await _pump(tester, putAwayTile: 4);
    await _openSheet(tester);

    expect(find.text('Image, not in use'), findsOne);
    expect(
      find.bySemanticsLabel('How helper\'s tile looks in a call'),
      findsOne,
    );
    expect(
      find.bySemanticsLabel('Remove helper\'s call tile picture'),
      findsOne,
    );
  });

  testWidgets('an older server is not asked for a bot\'s call tile', (
    tester,
  ) async {
    await _pump(tester, keepsTile: false);
    await _openSheet(tester);
    expect(find.text('Banner'), findsOne);
    expect(find.text('Tile in calls'), findsNothing);
  });

  testWidgets('a refused upload stays on the row as an error', (tester) async {
    usePicker(FakePlatformFile('a.gif', _gif));
    final server = await _pump(tester);
    server.refusal = 403;
    await _openSheet(tester);

    await _tapAndRun(tester, 'Add helper\'s banner image');

    expect(find.textContaining('upload the banner'), findsOneWidget);
    expect(find.bySemanticsLabel('Remove helper\'s banner'), findsNothing);
  });

  testWidgets('a failure after the sheet closed is shown on the bot row', (
    tester,
  ) async {
    usePicker(FakePlatformFile('a.gif', _gif));
    final server = await _pump(tester, avatarAt: 1);
    server
      ..refusal = 403
      ..gate = Completer<void>();
    await _openSheet(tester);
    await _tapAndRun(tester, 'Add helper\'s banner image');
    await tester.tap(find.bySemanticsLabel('Close'));
    await pumpFrames(tester);
    expect(find.textContaining('upload the banner'), findsNothing);

    // The held request belongs to real time, as the tap that started it did.
    await tester.runAsync(() async {
      server.gate!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await pumpFrames(tester);

    expect(find.textContaining('upload the banner'), findsOneWidget);

    // Trying the picture says nothing about the banner; trying the banner again does.
    server
      ..refusal = 200
      ..gate = null;
    await _openSheet(tester);
    await tester.tap(find.bySemanticsLabel('Change helper\'s picture'));
    await pumpFrames(tester);
    await tester.tap(find.text('Remove photo'));
    await pumpFrames(tester);
    expect(find.textContaining('upload the banner'), findsOneWidget);

    await _tapAndRun(tester, 'Add helper\'s banner image');
    expect(find.textContaining('upload the banner'), findsNothing);
  });

  testWidgets('the picture menu removes a bot picture on its own route', (
    tester,
  ) async {
    final server = await _pump(tester, avatarAt: 1);
    await _openSheet(tester);

    await tester.tap(find.bySemanticsLabel('Change helper\'s picture'));
    await pumpFrames(tester);
    await tester.tap(find.text('Remove photo'));
    await pumpFrames(tester);

    expect(server.requests, contains('DELETE /bots/$_bot/avatar'));
    expect(server.requests, isNot(contains('DELETE /me/avatar')));
  });

  testWidgets('an open card draws a new banner when the event arrives', (
    tester,
  ) async {
    final events = StreamController<ServerEvent>.broadcast();
    addTearDown(events.close);
    final server = await _pump(
      tester,
      events: events.stream,
      home: const Scaffold(
        body: MemberProfileBanner(
          profile: UserProfile(
            id: _bot,
            username: 'helper',
            displayName: 'helper',
            createdAt: 0,
          ),
        ),
      ),
    );
    expect(server.requests, isNot(contains('GET /users/$_bot/banner')));

    server.bannerAt = 2;
    events.add(const ProfileChanged(userId: _bot));
    await pumpFrames(tester);

    expect(server.requests, contains('GET /users/$_bot/banner'));
  });
}
