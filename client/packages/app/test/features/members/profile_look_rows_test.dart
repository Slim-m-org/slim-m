// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The ring switch and the call tile choice: what each sends, what shows while
/// it saves, and that a server without them shows neither.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/providers/profile_colour.dart';
import 'package:slimm_app/src/features/members/widgets/avatar_settings_section.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/colour_picking.dart';
import '../../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);
const _json = {'content-type': 'application/json'};

/// A server that keeps what it is sent, unless it [refuse]s; [knows] is false for one older than the fields.
class _Server {
  _Server({this.knows = true, this.refuse = false});

  final bool knows;
  final bool refuse;

  /// Holds every save back until it completes.
  Completer<void>? hold;
  final patches = <Map<String, dynamic>>[];
  final _look = <String, dynamic>{
    'profile_ring': true,
    'call_tile': 'banner',
    'call_tile_rgb': null,
  };

  Future<http.Response> answer(http.Request request) async {
    if (request.url.path != '/me') return http.Response('', 404);
    if (request.method == 'PATCH') {
      final patch = jsonDecode(request.body) as Map<String, dynamic>;
      patches.add(patch);
      await hold?.future;
      if (refuse) {
        return http.Response('{"error":"not now"}', 400, headers: _json);
      }
      _look.addAll(patch);
    }
    return http.Response(
      jsonEncode({
        'id': 'self',
        'username': 'ada',
        'display_name': 'Ada',
        'created_at': 0,
        'permissions': 0,
        'profile_color': 0,
        if (knows) ..._look,
      }),
      200,
      headers: _json,
    );
  }
}

Future<void> _pump(WidgetTester tester, _Server server) async {
  tester.view.physicalSize = const Size(900, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
        mockApiOverride(server.answer),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(
          body: SingleChildScrollView(child: AvatarSettingsSection()),
        ),
      ),
    ),
  );
  await pumpFrames(tester, frames: 10);
}

Future<void> _tap(WidgetTester tester, Finder what) async {
  await tester.tap(what);
  await pumpFrames(tester, frames: 20);
}

final _ring = find.bySemanticsLabel('Ring around your picture').last;
final _tileColour = colourRow('Tile colour');
final _green = hexOfColour(AppCanvasColors.cursors[4]);

Future<void> _pickGreen(WidgetTester tester) =>
    pickHex(tester, 'Tile colour', _green);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('switching the ring off saves only that', (tester) async {
    final server = _Server();
    await _pump(tester, server);
    await _tap(tester, _ring);
    expect(server.patches, [
      {'profile_ring': false},
    ]);
    await _tap(tester, _ring);
    expect(server.patches.last, {'profile_ring': true});
  });

  testWidgets('the profile colour is offered only while the ring is on', (
    tester,
  ) async {
    final server = _Server();
    await _pump(tester, server);
    final row = colourRow('Profile colour');
    expect(tester.getTopLeft(row).dy, greaterThan(tester.getTopLeft(_ring).dy));
    final chosen = hexOfColour(AppCanvasColors.cursors[0]);
    expect(find.text(chosen), findsOneWidget);

    await _tap(tester, _ring);
    expect(row, findsNothing);

    await _tap(tester, _ring);
    expect(row, findsOne);
    expect(find.text(chosen), findsOneWidget);
    expect(server.patches, [
      {'profile_ring': false},
      {'profile_ring': true},
    ]);
  });

  testWidgets('each tile choice saves, and a colour offers its row', (
    tester,
  ) async {
    final server = _Server();
    await _pump(tester, server);
    expect(_tileColour, findsNothing);

    await _tap(tester, find.text('Plain'));
    expect(server.patches.single, {'call_tile': 'plain'});
    expect(_tileColour, findsNothing);

    await _tap(tester, find.text('A colour'));
    expect(server.patches.last, {'call_tile': 'color'});
    expect(_tileColour, findsOne);

    await _pickGreen(tester);
    expect(server.patches.last, {
      'call_tile': 'color',
      'call_tile_rgb': rgbOf(AppCanvasColors.cursors[4]),
    });

    await _tap(tester, find.text('Your banner'));
    expect(server.patches.last, {'call_tile': 'banner'});
    expect(_tileColour, findsNothing);
  });

  testWidgets('a colour picked while a save is slow outlives later choices', (
    tester,
  ) async {
    final server = _Server();
    await _pump(tester, server);
    server.hold = Completer();
    await _tap(tester, find.text('A colour'));
    await _pickGreen(tester);
    await _tap(tester, find.text('Plain'));
    await _tap(tester, find.text('A colour'));
    expect(find.text(_green), findsOne, reason: 'while it waits');

    server.hold!.complete();
    await pumpFrames(tester, frames: 20);
    expect(server.patches, [
      {'call_tile': 'color'},
      {
        'call_tile': 'color',
        'call_tile_rgb': rgbOf(AppCanvasColors.cursors[4]),
      },
    ]);
    expect(find.text(_green), findsOne, reason: 'once saved');
  });

  testWidgets('a refused choice goes back and says why', (tester) async {
    final server = _Server(refuse: true);
    await _pump(tester, server);
    await _tap(tester, find.text('A colour'));
    expect(find.text('Could not save your call tile. Not now.'), findsOne);
    expect(_tileColour, findsNothing);
  });

  testWidgets('a server that cannot keep them shows neither', (tester) async {
    await _pump(tester, _Server(knows: false));
    expect(find.text('Username'), findsOne);
    expect(find.text('Ring around your picture'), findsNothing);
    expect(find.text('Your tile in calls'), findsNothing);
  });

  test('the card draws no ring once its owner switched it off', () {
    UserProfile profile({required bool ring}) => UserProfile(
      id: 'a',
      username: 'ada',
      displayName: 'Ada',
      createdAt: 0,
      profileColor: 0,
      profileRing: ring,
    );
    const surface = Color(0xFFFFFFFF);
    expect(profileRingColour(profile(ring: true), surface), isNotNull);
    expect(profileRingColour(profile(ring: false), surface), isNull);
  });
}
