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
import 'package:slimm_app/src/features/channels/providers/mounted_channels.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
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

final _perms = StateProvider<int>((ref) => Perm.sendMessages);

class _NeverMounted extends MountedChannels {
  @override
  bool isOpen(String channelId) => false;
}

Future<({ProviderContainer container, SlimmDatabase db})> _open(
  WidgetTester tester, {
  Size size = const Size(1400, 900),
  Map<String, dynamic> hit = _hit,
  String initial = '/channels',
  List<Override> extra = const [],
}) async {
  final setup = setupPalette(
    hits: [hit],
    overrides: [
      myChannelPermissionsProvider(
        'ch1',
      ).overrideWith((ref) => ref.watch(_perms)),
      ...extra,
    ],
  );
  await MessageStore(setup.db).upsertChannels(const [
    api.Channel(id: 'ch1', name: 'general', kind: 'text', createdAt: 0),
  ]);
  await pump(tester, setup.container, size: size, initial: initial);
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

  testWidgets('Reply appears in an open menu once permissions land', (
    tester,
  ) async {
    final setup = await _open(tester, size: const Size(390, 844));
    setup.container.read(_perms.notifier).state = 0;
    await tester.longPress(find.text(_hitText), warnIfMissed: false);
    await pumpFrames(tester);
    expect(find.text('Copy text'), findsOneWidget);
    expect(find.text('Reply'), findsNothing);

    setup.container.read(_perms.notifier).state = Perm.sendMessages;
    await pumpFrames(tester);

    expect(find.text('Reply'), findsOneWidget);

    await teardown(tester, setup.container, setup.db);
  });

  testWidgets('removing one of two reactions keeps the other set', (
    tester,
  ) async {
    const up = '\u{1F44D}';
    const heart = '\u{2764}\u{FE0F}';
    final setup = await _open(
      tester,
      hit: {
        ..._hit,
        'reactions': [
          {'emoji': up, 'count': 1, 'reacted': true},
          {'emoji': heart, 'count': 1, 'reacted': true},
        ],
      },
    );
    await _rightClickHit(tester);
    await tester.tap(find.text(up).last);
    await pumpFrames(tester);

    final held = setup.container.read(messageExtrasProvider)['m1']!.reactions;
    expect(held.firstWhere((r) => r.emoji == heart).reacted, isTrue);
    await _rightClickHit(tester);
    await tester.tap(find.text(heart).last);
    await pumpFrames(tester);

    final after = setup.container.read(messageExtrasProvider)['m1']!.reactions;
    expect(after.any((r) => r.emoji == heart && r.reacted), isFalse);

    await teardown(tester, setup.container, setup.db);
  });

  testWidgets('reply in a channel with no chat open queues nothing', (
    tester,
  ) async {
    final setup = await _open(
      tester,
      initial: '/channels/ch1',
      extra: [mountedChannelsProvider.overrideWith((ref) => _NeverMounted())],
    );
    await _rightClickHit(tester);
    await tester.tap(find.text('Reply'));
    await pumpFrames(tester, frames: 30);

    expect(setup.container.read(pendingReplyProvider), isNull);

    await teardown(tester, setup.container, setup.db);
  });
}
