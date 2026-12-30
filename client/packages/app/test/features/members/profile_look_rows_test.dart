// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The ring switch and the call tile choice: what each sends, what shows while
/// it saves, and that a server without them shows neither.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Tristate;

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
final _tileColours = find.bySemanticsLabel(RegExp('^Tile colour: '));

bool _chosen(WidgetTester tester, Finder swatch) =>
    tester.getSemantics(swatch).getSemanticsData().flagsCollection.isSelected ==
    Tristate.isTrue;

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

  testWidgets('each tile choice saves, and a colour offers its swatches', (
    tester,
  ) async {
    final server = _Server();
    await _pump(tester, server);
    expect(_tileColours, findsNothing);

    await _tap(tester, find.text('Plain'));
    expect(server.patches.single, {'call_tile': 'plain'});
    expect(_tileColours, findsNothing);

    await _tap(tester, find.text('A colour'));
    expect(server.patches.last, {'call_tile': 'color'});
    expect(_tileColours, findsNWidgets(7));

    await _tap(tester, find.bySemanticsLabel('Tile colour: Green'));
    expect(server.patches.last, {
      'call_tile': 'color',
      'call_tile_rgb': rgbOf(AppCanvasColors.cursors[4]),
    });

    await _tap(tester, find.text('Your banner'));
    expect(server.patches.last, {'call_tile': 'banner'});
    expect(_tileColours, findsNothing);
  });

  testWidgets('a colour picked while a save is slow outlives later choices', (
    tester,
  ) async {
    final server = _Server();
    await _pump(tester, server);
    server.hold = Completer();
    final green = find.bySemanticsLabel('Tile colour: Green');
    await _tap(tester, find.text('A colour'));
    await _tap(tester, green);
    await _tap(tester, find.text('Plain'));
    await _tap(tester, find.text('A colour'));
    expect(_chosen(tester, green), isTrue, reason: 'while it waits');

    server.hold!.complete();
    await pumpFrames(tester, frames: 20);
    expect(server.patches, [
      {'call_tile': 'color'},
      {
        'call_tile': 'color',
        'call_tile_rgb': rgbOf(AppCanvasColors.cursors[4]),
      },
    ]);
    expect(_chosen(tester, green), isTrue, reason: 'once saved');
  });

  testWidgets('a refused choice goes back and says why', (tester) async {
    final server = _Server(refuse: true);
    await _pump(tester, server);
    await _tap(tester, find.text('A colour'));
    expect(find.text('Could not save your call tile. Not now.'), findsOne);
    expect(_tileColours, findsNothing);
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
