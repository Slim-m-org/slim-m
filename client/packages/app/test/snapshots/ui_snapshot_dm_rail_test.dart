// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Twenty direct messages as the rail draws them on a phone's drawer and a
/// desktop window, at five, ten and with unread ones hidden, and the setting.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/dm_list.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail.dart';
import 'package:slimm_app/src/providers/providers.dart';

import '../support/dm_rail_harness.dart';
import '../ui_snapshot_support.dart';

const _names = [
  'Ada', 'Bram', 'Celia', 'Dmitri', 'Esme', 'Farid', 'Greta', 'Hugo', //
  'Ines', 'Jonas', 'Kiri', 'Lior', 'Mina', 'Noor', 'Otto', 'Pia', 'Quinn',
  'Ravi', 'Sana', 'Teo',
];

Future<void> _seed(WidgetTester tester, int rows) async {
  final container = ProviderScope.containerOf(
    tester.element(find.byKey(ChannelRail.surfaceKey).first),
  );
  await container.read(railDmRowsControllerProvider.notifier).select(rows);
  final store = await container.read(storeProvider.future);
  await store.upsertChannels([
    for (final (i, name) in _names.indexed)
      api.Channel(id: 'shot-$i', name: name, kind: 'dm', createdAt: 1000 - i),
  ]);
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 350));
  }
}

Future<void> _markUnread(WidgetTester tester, int count) async {
  final container = ProviderScope.containerOf(
    tester.element(find.byKey(ChannelRail.surfaceKey).first),
  );
  final store = await container.read(storeProvider.future);
  for (var i = 0; i < count; i++) {
    await store.applyMessage(
      api.Message(
        id: 'said-$i',
        channelId: 'shot-$i',
        authorId: 'peer-$i',
        authorDisplayName: _names[i],
        seq: 1,
        content: 'hello',
        createdAt: 1000000 - i,
        editedAt: null,
      ),
    );
  }
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 350));
  }
}

void main() {
  setUpAll(loadRealFonts);

  for (final rows in const [5, 10]) {
    for (final viewport in const ['phone-portrait', 'desktop']) {
      testWidgets('rail with $rows at $viewport', (tester) async {
        await renderSurface(
          tester,
          viewport == 'desktop' ? '/channels/c-general' : '/channels',
          viewport,
          'dark',
          'dm-rail-$rows-$viewport',
          afterSettle: (tester) => _seed(tester, rows),
        );
      });
    }
  }

  for (final viewport in const ['phone-portrait', 'desktop']) {
    testWidgets('hidden unread under a hovered heading at $viewport', (
      tester,
    ) async {
      await renderSurface(
        tester,
        viewport == 'desktop' ? '/channels/c-general' : '/channels',
        viewport,
        'dark',
        'dm-rail-unread-$viewport',
        afterSettle: (tester) async {
          await _seed(tester, 5);
          await _markUnread(tester, 15);
          if (viewport != 'desktop') return;
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: Offset.zero);
          addTearDown(mouse.removePointer);
          await mouse.moveTo(tester.getCenter(find.text('Direct messages')));
          await tester.pump(const Duration(milliseconds: 350));
        },
      );
    });
  }

  testWidgets('hidden unread on a narrow phone at 130 per cent', (
    tester,
  ) async {
    final fixture = await pumpDmShell(
      tester,
      size: const Size(360, 800),
      route: '/channels',
      textScaler: const TextScaler.linear(1.3),
    );
    await withFixtureTeardown(tester, fixture, () async {
      for (var i = 0; i < 24; i++) {
        await sayInDm(fixture.container, i);
      }
      await dmFrames(tester);
      expect(find.text('12 more unread'), findsOneWidget);
      await writeSnapshot(tester, 'dm-rail-unread-360-text130');
    });
  });

  for (final viewport in const ['phone-portrait', 'laptop-1280']) {
    testWidgets('the setting at $viewport', (tester) async {
      await renderSurface(
        tester,
        '/settings?pane=appearance&page=display',
        viewport,
        'dark',
        'dm-rail-setting-$viewport',
        afterSettle: (tester) async {
          await Scrollable.ensureVisible(
            tester.element(find.text('Direct messages shown')),
            alignment: 0.4,
          );
          await tester.pump();
        },
      );
    });
  }
}
