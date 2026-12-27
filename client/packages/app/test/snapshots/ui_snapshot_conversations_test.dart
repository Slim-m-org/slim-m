// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The direct messages page with many, one and no conversations, searched and
/// filtered, on phones and a desktop, in the themes people use it in.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/providers/providers.dart';

import '../support/conversations_fixture.dart';
import '../ui_snapshot_support.dart';
import 'ui_snapshot_themes_fixture.dart';

const _narrow = Size(360, 780);

final _screen = find.byKey(const ValueKey('all-messages-screen'));

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(_screen));

Future<void> _many(WidgetTester tester) async {
  await seedConversations(_container(tester));
  await conversationFrames(tester);
}

void _shot(
  String name,
  String viewport, {
  String theme = 'dark',
  Size? size,
  double textScale = 1,
  ThemeSlot? worn,
  Future<void> Function(WidgetTester tester) seed = _many,
}) => testWidgets('direct messages: $name', (tester) async {
  await renderSurface(
    tester,
    '/messages',
    viewport,
    theme,
    'dm-page-$name',
    textScaler: textScale == 1 ? null : TextScaler.linear(textScale),
    overrides: [
      ...conversationsOverrides(),
      if (worn != null) ...themesFixture(selection: wearing(worn)),
    ],
    afterSettle: (tester) async {
      if (size != null) tester.view.physicalSize = size;
      await seed(tester);
      if (worn != null) await decodePictures(tester);
    },
  );
});

void main() {
  setUpAll(loadRealFonts);

  for (final theme in const ['dark', 'light', 'halloween']) {
    _shot('390-$theme', 'phone-portrait', theme: theme);
    _shot('desktop-$theme', 'desktop', theme: theme);
  }
  for (final id in const ['deep-forest', 'heather']) {
    final slot = officialSlot(id);
    snapshotThemes[id] = (brightness: slot.brightness, tokens: slot.tokens);
    _shot('390-$id', 'phone-portrait', theme: id, worn: slot);
    _shot('desktop-$id', 'desktop', theme: id, worn: slot);
  }
  _shot('360', 'phone-portrait', size: _narrow);
  _shot('360-text130', 'phone-portrait', size: _narrow, textScale: 1.3);

  _shot(
    'few',
    'phone-portrait',
    seed: (tester) async {
      final container = _container(tester);
      await clearConversations(container);
      final store = await container.read(storeProvider.future);
      await store.upsertChannels([
        conversation('dm-ada', 'Ada Marsh', peer: 'u-ada'),
        conversation('dm-ines', 'Ines Bright', peer: 'u-ines'),
      ]);
      await store.applyMessage(
        said(
          'dm-ada',
          conversationsSelf,
          conversationsNow.millisecondsSinceEpoch,
          'Good morning',
        ),
        markRead: true,
      );
      await conversationFrames(tester);
    },
  );
  for (final viewport in phoneAndDesktop) {
    _shot(
      'none-$viewport',
      viewport,
      seed: (tester) async {
        await clearConversations(_container(tester));
        await conversationFrames(tester);
      },
    );
  }
  _shot(
    'unread',
    'phone-portrait',
    seed: (tester) async {
      await _many(tester);
      await tester.tap(find.byKey(const ValueKey('all-messages-unread')));
      await conversationFrames(tester);
    },
  );
  _shot(
    'nothing-unread',
    'phone-portrait',
    seed: (tester) async {
      final container = _container(tester);
      await clearConversations(container);
      final store = await container.read(storeProvider.future);
      await store.upsertChannels([
        conversation('dm-ines', 'Ines Bright', peer: 'u-ines'),
      ]);
      await tester.tap(find.byKey(const ValueKey('all-messages-unread')));
      await conversationFrames(tester);
    },
  );
  for (final viewport in phoneAndDesktop) {
    _shot(
      'no-match-$viewport',
      viewport,
      seed: (tester) async {
        await _many(tester);
        await tester.enterText(
          find.byKey(const ValueKey('all-messages-search')),
          'greenhouse',
        );
        await conversationFrames(tester);
      },
    );
  }
  _shot(
    'new-one-picked',
    'phone-portrait',
    seed: (tester) async {
      await tester.tap(find.byKey(const ValueKey('all-messages-new')));
      await conversationFrames(tester);
      await tester.tap(find.text('Ada Marsh').last);
      await conversationFrames(tester);
    },
  );
}
