// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The real shell with a hundred direct messages: the rail lists a few and
/// keeps the channels in reach, and All messages builds only what is near.
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/channels/providers/channel_drafts.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';
import '../../ui_snapshot_support.dart';

const _count = 100;

/// The rail's rows by default: the newest, which here is the highest number.
const _newest = _count - 1;

String _name(int i) => 'Person ${i.toString().padLeft(3, '0')}';

final _live = StreamController<api.ServerEvent>.broadcast();

Finder _row(int i) => find.byKey(ValueKey('dm-$i')).first;

/// The ids whose call roster was asked for.
final _asked = <String>{};

/// The conversation somebody else is calling in, if any.
String? _calling;

Future<http.Response> _respond(http.Request request) async {
  final path = request.url.path;
  if (path.endsWith('/voice/roster')) {
    final id = path.split('/').reversed.elementAt(2);
    _asked.add(id);
    if (id == _calling) {
      return jsonHttpResponse({
        'participants': [
          {
            'user_id': 'peer',
            'identity': 'peer',
            'display_name': 'Peer',
            'joined_at': 0,
            'muted': false,
            'video': false,
            'screen': false,
          },
        ],
      });
    }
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
  _calling = null;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final fixture = await fixtureContainer(
    extraOverrides: [
      liveEventsProvider.overrideWithValue(_live.stream),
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
  // The fixture's own conversation would take one of the eight rows.
  for (final held in await store.allChannels()) {
    if (held.kind == 'dm') await store.removeChannel(held.id);
  }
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
    Scrollable.of(tester.element(_row(_newest))).position;

void main() {
  testWidgets('a hundred conversations leave eight rows, one way to the rest '
      'and the channels on screen', (tester) async {
    final fixture = await _pumpShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      expect(_builtRows(), 8);
      expect(_asked.where((id) => id.startsWith('dm-')).length, 8);
      expect(find.text('92 more'), findsOneWidget);
      expect(tester.getRect(find.text('general').first).bottom, lessThan(900));
      expect(
        tester.getRect(_row(_newest)).top,
        lessThan(tester.getRect(_row(_newest - 1)).top),
      );
    });
  });

  testWidgets('All messages builds and asks about only the rows near the '
      'viewport, and reaches the oldest', (tester) async {
    final fixture = await _pumpShell(
      tester,
      size: const Size(390, 844),
      route: '/channels',
    );
    await withFixtureTeardown(tester, fixture, () async {
      _asked.clear();
      await tester.tap(find.text('All messages'));
      await _frames(tester);
      expect(_listedRows(), lessThan(30));
      expect(_asked.length, lessThan(30));

      final position = _listPosition(tester);
      position.jumpTo(position.maxScrollExtent);
      await _frames(tester);
      expect(_inList(_name(0)), findsOneWidget);
      expect(_asked, contains('dm-0'));
    });
  });

  testWidgets('Tab walks every rail row in order, then the way to the rest', (
    tester,
  ) async {
    final fixture = await _pumpShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      final reached = <int>[];
      for (var press = 0; press < 60 && reached.length < 8; press++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 350));
        final focused = _focusedRow();
        if (focused != null && !reached.contains(focused)) reached.add(focused);
      }
      expect(reached, [for (var i = 0; i < 8; i++) _newest - i]);
    });
  });

  testWidgets('a new message moves no row under a resting pointer, and moves '
      'it once the pointer leaves', (tester) async {
    final fixture = await _pumpShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      final top = tester.getRect(_row(_newest));
      final third = tester.getRect(_row(_newest - 2));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: top.center);
      await mouse.moveTo(third.center);
      await tester.pump();

      await _say(fixture.container, 10);
      await _frames(tester);
      expect(tester.getRect(_row(_newest)).top, top.top);
      expect(tester.getRect(_row(_newest - 2)).top, third.top);
      expect(find.text(_name(10)), findsNothing);

      await mouse.moveTo(const Offset(900, 400));
      await _frames(tester);
      expect(tester.getRect(_row(10)).top, top.top);
      await mouse.removePointer();
    });
  });

  testWidgets('a row with its menu open is not pushed out of the rail', (
    tester,
  ) async {
    final fixture = await _pumpShell(
      tester,
      size: const Size(390, 844),
      route: '/channels',
    );
    await withFixtureTeardown(tester, fixture, () async {
      await tester.longPress(_row(_newest - 7));
      await _frames(tester);
      expect(find.text('Close DM'), findsOneWidget);
      for (var i = 0; i < 8; i++) {
        await _say(fixture.container, i);
      }
      await _frames(tester);
      expect(_inRail(_name(_newest - 6)), findsNothing);
      expect(_inRail(_name(_newest - 7)), findsOneWidget);
    });
  });

  testWidgets('a finger holds the order until it lifts', (tester) async {
    final fixture = await _pumpShell(
      tester,
      size: const Size(390, 844),
      route: '/channels',
    );
    await withFixtureTeardown(tester, fixture, () async {
      final top = tester.getRect(_row(_newest)).top;
      final finger = await tester.startGesture(
        tester.getCenter(_row(_newest - 3)),
      );
      await _say(fixture.container, 10);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.getRect(_row(_newest)).top, top);
      expect(find.text(_name(10)), findsNothing);

      await finger.cancel();
      await _frames(tester);
      expect(tester.getRect(_row(10)).top, top);
    });
  });

  testWidgets('keyboard focus stays on its conversation as the order changes', (
    tester,
  ) async {
    final fixture = await _pumpShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      // The oldest listed one, which eight newer messages would push out.
      for (var press = 0; press < 60 && _focusedRow() != 92; press++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 350));
      }
      for (var i = 0; i < 8; i++) {
        await _say(fixture.container, i);
      }
      await _frames(tester);
      expect(_focusedRow(), 92);
    });
  });

  testWidgets('a row arriving above a scrolled rail leaves the channels where '
      'they were', (tester) async {
    final fixture = await _pumpShell(
      tester,
      size: const Size(1280, 420),
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      final position = _railPosition(tester);
      final row = tester.getRect(_row(_newest)).height;
      position.jumpTo(row * 3);
      await _frames(tester);
      final general = find.descendant(
        of: find.byKey(ChannelRail.surfaceKey),
        matching: find.text('general'),
      );
      final before = tester.getRect(general).top;

      // Twelve unread ones: the section grows by four rows.
      for (var i = 0; i < 12; i++) {
        await _say(fixture.container, i);
      }
      await _frames(tester);
      expect(tester.getRect(general).top, before);
    });
  });

  testWidgets('an old one with a draft or a call starting stays listed', (
    tester,
  ) async {
    final fixture = await _pumpShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      expect(_inRail(_name(12)), findsNothing);
      expect(_inRail(_name(20)), findsNothing);
      await fixture.container.read(channelDraftsProvider).restored;
      fixture.container.read(channelDraftsProvider).save('dm-12', 'half');
      _calling = 'dm-20';
      _live.add(const api.VoiceActivityChanged(channelId: 'dm-20'));
      await _frames(tester);
      expect(_inRail(_name(12)), findsOneWidget);
      expect(_inRail(_name(20)), findsOneWidget);

      fixture.container.read(channelDraftsProvider).clear('dm-12');
      await _frames(tester);
      expect(_inRail(_name(12)), findsNothing);
    });
  });

  testWidgets('cycling goes through the listed conversations only', (
    tester,
  ) async {
    final fixture = await _pumpShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/dm-${_newest - 7}',
    );
    await withFixtureTeardown(tester, fixture, () async {
      final router = GoRouter.of(
        tester.element(find.byKey(ChannelRail.surfaceKey)),
      );
      String location() => router.routerDelegate.currentConfiguration.uri.path;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await waitUntil(
        tester,
        () => location() != '/channels/dm-${_newest - 7}',
        reason: 'cycling went nowhere',
      );
      expect(location(), startsWith('/channels/c-'));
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
      final height = tester.getRect(_row(_newest)).height;
      expect(tester.getRect(_row(_newest - 1)).height, height);
      expect(_builtRows(), 8);
    });
  });

  testWidgets('large text in a wide window keeps All messages readable', (
    tester,
  ) async {
    await tester.runAsync(loadRealFonts);
    final fixture = await _pumpShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
      textScaler: const TextScaler.linear(2),
    );
    await withFixtureTeardown(tester, fixture, () async {
      final label = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.byKey(ChannelRail.surfaceKey),
          matching: find.text('All messages'),
        ),
      );
      expect(label.didExceedMaxLines, isFalse);
    });
  });

  testWidgets('an old conversation opened from elsewhere is listed, learns of '
      'its call, and the drawer opens at it', (tester) async {
    final fixture = await _pumpShell(
      tester,
      size: const Size(390, 844),
      route: '/channels/dm-9',
    );
    await withFixtureTeardown(tester, fixture, () async {
      expect(_asked, contains('dm-9'));

      tester.state<ScaffoldState>(_drawerHolder).openDrawer();
      await _frames(tester);
      final shown = tester.getRect(
        find.descendant(
          of: find.byKey(ChannelRail.surfaceKey),
          matching: find.text(_name(9)),
        ),
      );
      expect(shown.top, greaterThan(0));
      expect(shown.bottom, lessThan(844));
    });
  });
}

Finder _inRail(String text) => find.descendant(
  of: find.byKey(ChannelRail.surfaceKey),
  matching: find.text(text),
);

Future<void> _say(ProviderContainer container, int i) async {
  final store = await container.read(storeProvider.future);
  await store.applyMessage(
    api.Message(
      id: 'said-$i',
      channelId: 'dm-$i',
      authorId: 'peer-$i',
      authorDisplayName: _name(i),
      seq: 1,
      content: 'hello',
      createdAt: 1000000 + i,
      editedAt: null,
    ),
  );
}

final _list = find.byKey(const ValueKey('all-messages-screen'));

Finder _inList(String text) =>
    find.descendant(of: _list, matching: find.text(text));

int _listedRows() => [
  for (var i = 0; i < _count; i++) i,
].where((i) => _inList(_name(i)).evaluate().isNotEmpty).length;

ScrollPosition _listPosition(WidgetTester tester) =>
    Scrollable.of(tester.element(_inList(_name(_newest)))).position;
