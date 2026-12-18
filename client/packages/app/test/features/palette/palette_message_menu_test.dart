// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A message hit in the palette has its own menu: copy, forward and reply without opening the channel first.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/messages/providers/pending_reply.dart';
import 'package:slimm_app/src/features/palette/widgets/command_palette.dart'
    show paletteSearchDebounce;
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_data/data.dart';

import '../../command_palette_harness.dart';
import '../../support/async_wait.dart';

const _input = Key('command-palette-input');
const _hitText = 'zebra crossing';

const _hit = {
  'id': 'm1',
  'channel_id': 'ch1',
  'author_id': 'other',
  'author_display_name': 'Ren',
  'seq': 1,
  'content': _hitText,
  'created_at': 0,
  'edited_at': null,
};

Future<({ProviderContainer container, SlimmDatabase db})> _open(
  WidgetTester tester, {
  Size size = const Size(1400, 900),
}) async {
  final setup = setupPalette(
    hits: const [_hit],
    overrides: [
      myChannelPermissionsProvider('ch1').overrideWithValue(Perm.sendMessages),
    ],
  );
  await MessageStore(setup.db).upsertChannels(const [
    api.Channel(id: 'ch1', name: 'general', kind: 'text', createdAt: 0),
  ]);
  await pump(tester, setup.container, size: size);
  await pressCtrlK(tester);
  await tester.enterText(find.byKey(_input), 'zebra');
  await tester.pump(paletteSearchDebounce);
  await pumpFrames(tester);
  return setup;
}

String _path(WidgetTester tester) =>
    GoRouterState.of(tester.element(find.text('conversation').first)).uri.path;

List<String> _clipboardWrites(WidgetTester tester) {
  final writes = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        writes.add((call.arguments as Map)['text'] as String);
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return writes;
}

Future<void> _rightClickHit(WidgetTester tester) async {
  await tester.tap(
    find.text(_hitText),
    buttons: kSecondaryButton,
    warnIfMissed: false,
  );
  await pumpFrames(tester);
}

void main() {
  testWidgets('right-click on a hit offers copy, forward and reply', (
    tester,
  ) async {
    final setup = await _open(tester);
    await _rightClickHit(tester);

    expect(find.text('Copy text'), findsOneWidget);
    expect(find.text('Forward message'), findsOneWidget);
    expect(find.text('Reply'), findsOneWidget);
    expect(find.text('Edit'), findsNothing);
    expect(find.text('Delete'), findsNothing);

    await teardown(tester, setup.container, setup.db);
  });

  testWidgets('copy text copies the hit and leaves the palette open', (
    tester,
  ) async {
    final writes = _clipboardWrites(tester);
    final setup = await _open(tester);
    await _rightClickHit(tester);
    await tester.tap(find.text('Copy text'));
    await pumpFrames(tester);

    expect(writes, [_hitText]);
    expect(find.byKey(_input), findsOneWidget);
    expect(_path(tester), '/channels');

    await teardown(tester, setup.container, setup.db);
  });

  testWidgets('reply opens the channel and queues the reply target', (
    tester,
  ) async {
    final setup = await _open(tester);
    await _rightClickHit(tester);
    await tester.tap(find.text('Reply'));
    await pumpFrames(tester, frames: 30);

    expect(find.byKey(_input), findsNothing);
    expect(_path(tester), '/channels/ch1');
    expect(setup.container.read(pendingReplyProvider)?.id, 'm1');

    await teardown(tester, setup.container, setup.db);
  });

  testWidgets('the context-menu key opens the highlighted hit menu', (
    tester,
  ) async {
    final setup = await _open(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await pumpFrames(tester);

    expect(find.text('Copy text'), findsOneWidget);

    await teardown(tester, setup.container, setup.db);
  });

  testWidgets(
    'a long press on a phone opens the menu and does not open the hit',
    (tester) async {
      final setup = await _open(tester, size: const Size(390, 844));
      await tester.longPress(find.text(_hitText), warnIfMissed: false);
      await pumpFrames(tester);

      expect(find.text('Copy text'), findsOneWidget);
      expect(find.byKey(_input), findsOneWidget);

      await teardown(tester, setup.container, setup.db);
    },
  );
}
