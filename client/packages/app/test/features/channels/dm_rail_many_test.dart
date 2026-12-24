// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The real shell with a hundred direct messages: only the rows near the
/// viewport are built and asked about, and every one is still reachable.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/channels/widgets/channel_rail.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_support.dart';

const _count = 100;

String _name(int i) => 'Person ${i.toString().padLeft(3, '0')}';

Finder _row(int i) => find.byKey(ValueKey('dm-$i')).first;

/// The ids whose call roster was asked for.
final _asked = <String>{};

Future<http.Response> _respond(http.Request request) {
  final path = request.url.path;
  if (path.endsWith('/voice/roster')) {
    _asked.add(path.split('/').reversed.elementAt(2));
  }
  return fixtureResponse(request);
}

Future<({ProviderContainer container, SlimmDatabase db})> _pumpShell(
  WidgetTester tester, {
  required Size size,
  required String route,
  TextScaler? textScaler,
}) async {
  _asked.clear();
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final fixture = await fixtureContainer(
    extraOverrides: [
      apiProvider.overrideWith((ref) {
        final client = api.SlimmApi(
          baseUrl: Uri.parse('http://localhost:8080'),
          session: ref.watch(sessionProvider),
          httpClient: MockClient(_respond),
        );
        ref.onDispose(client.close);
        return client;
      }),
    ],
  );
  final store = await fixture.container.read(storeProvider.future);
  await store.upsertChannels([
    for (var i = 0; i < _count; i++)
      api.Channel(
        id: 'dm-$i',
        name: _name(i),
        kind: 'dm',
        createdAt: 1000 + i,
        dmParticipantId: 'peer-$i',
      ),
  ]);
  final app = MaterialApp.router(
    theme: buildTheme(Brightness.dark, AppTokens.dark),
    routerConfig: fixtureRouter(route),
    builder: appChromeBuilder,
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: fixture.container,
      child: textScaler == null
          ? app
          : MediaQuery(
              data: MediaQueryData(size: size, textScaler: textScaler),
              child: app,
            ),
    ),
  );
  await _frames(tester);
  return fixture;
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 350));
  }
}

int _builtRows() => [
  for (var i = 0; i < _count; i++) i,
].where((i) => find.text(_name(i)).evaluate().isNotEmpty).length;

final _drawerHolder = find.byWidgetPredicate(
  (w) => w is Scaffold && w.drawer != null,
);

/// The conversation whose row holds the keyboard, if one does.
int? _focusedRow() {
  int? row;
  FocusManager.instance.primaryFocus?.context?.visitAncestorElements((a) {
    final key = a.widget.key;
    if (key is! ValueKey<String> || !key.value.startsWith('dm-')) return true;
    row = int.parse(key.value.substring(3));
    return false;
  });
  return row;
}

ScrollPosition _railPosition(WidgetTester tester) =>
    Scrollable.of(tester.element(_row(0))).position;

void main() {
  testWidgets('a hundred conversations build and ask about only those near '
      'the viewport, at their true places', (tester) async {
    final fixture = await _pumpShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      expect(_builtRows(), lessThan(45));
      expect(_asked.where((id) => id.startsWith('dm-')).length, lessThan(45));

      final first = tester.getRect(_row(0));
      final position = _railPosition(tester);
      position.jumpTo(60 * first.height);
      await _frames(tester);
      expect(tester.getRect(_row(60)).top, moreOrLessEquals(first.top));
      expect(find.text(_name(0)), findsNothing);
      expect(_asked, contains('dm-60'));

      position.jumpTo(position.maxScrollExtent);
      await _frames(tester);
      expect(find.text(_name(_count - 1)), findsOneWidget);
      expect(find.text('general'), findsWidgets);
    });
  });

  testWidgets('scrolling the conversations does not repaint the rail', (
    tester,
  ) async {
    final fixture = await _pumpShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      final position = _railPosition(tester);
      final row = tester.getRect(_row(0)).height;
      var painted = 0;
      debugOnProfilePaint = (_) => painted++;
      for (var i = 1; i <= 30; i++) {
        position.jumpTo(i * row);
        await tester.pump(const Duration(milliseconds: 16));
      }
      debugOnProfilePaint = null;
      // An entering row paints itself; the rows already there must not.
      expect(painted / 30, lessThan(400));
    });
  });

  testWidgets('Tab walks every conversation in order', (tester) async {
    final fixture = await _pumpShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      // Away and back, so the top rows are built after the ones below them.
      final position = _railPosition(tester);
      position.jumpTo(20 * tester.getRect(_row(0)).height);
      await _frames(tester);
      position.jumpTo(0);
      await _frames(tester);

      final reached = <int>[];
      for (var press = 0; press < 300 && reached.length < _count; press++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 350));
        final focused = _focusedRow();
        if (focused != null && !reached.contains(focused)) reached.add(focused);
      }
      expect(reached, [for (var i = 0; i < _count; i++) i]);
    });
  });

  testWidgets('a phone at 130 per cent lays a hundred out without overflow', (
    tester,
  ) async {
    final fixture = await _pumpShell(
      tester,
      size: const Size(360, 800),
      route: '/channels',
      textScaler: const TextScaler.linear(1.3),
    );
    await withFixtureTeardown(tester, fixture, () async {
      expect(tester.takeException(), isNull);
      final height = tester.getRect(_row(0)).height;
      expect(tester.getRect(_row(1)).height, height);
      expect(_builtRows(), lessThan(30));
    });
  });

  testWidgets('a conversation opened from elsewhere learns of its call with '
      'the rail shut, and the drawer opens at it', (tester) async {
    final fixture = await _pumpShell(
      tester,
      size: const Size(390, 844),
      route: '/channels/dm-90',
    );
    await withFixtureTeardown(tester, fixture, () async {
      expect(_asked, contains('dm-90'));

      tester.state<ScaffoldState>(_drawerHolder).openDrawer();
      await _frames(tester);
      final shown = tester.getRect(
        find.descendant(
          of: find.byKey(ChannelRail.surfaceKey),
          matching: find.text(_name(90)),
        ),
      );
      expect(shown.top, greaterThan(0));
      expect(shown.bottom, lessThan(844));
    });
  });
}
