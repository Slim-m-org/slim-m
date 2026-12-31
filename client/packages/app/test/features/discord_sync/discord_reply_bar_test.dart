// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The reply bar's "Send to Discord" switch: only for a message that is on
/// Discord too, for whoever can write there, and without a word in height.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_by_id_provider.dart';
import 'package:slimm_app/src/features/discord_sync/providers/discord_reply.dart';
import 'package:slimm_app/src/features/messages/widgets/reply_banner.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/fake_api.dart';
import '../messages/message_row_harness.dart';

const _switch = 'Send to Discord';
const _link = 'Link Discord to reply there';
const _barKey = Key('bar');

Message _parent({bool onDiscord = true}) => Message(
  id: 'p',
  channelId: 'c1',
  authorId: 'mara',
  authorDisplayName: 'Mara',
  seq: 1,
  content: 'can you look at this today?',
  createdAt: 0,
  onDiscord: onDiscord,
  pending: false,
  failed: false,
);

Channel _channel(api.DiscordLinkMode? sync, {bool isThread = false}) => Channel(
  id: 'c1',
  name: 'general',
  kind: 'text',
  createdAt: 0,
  cursor: 0,
  lastReadSeq: 0,
  mentionedSeq: 0,
  isPersonalSpace: false,
  position: 0,
  slowModeSeconds: 0,
  joinMuted: false,
  discordSync: sync,
  parentMessageId: isThread ? 'p0' : null,
);

List<Override> _server({
  bool canReply = true,
  bool hasAccount = true,
  api.DiscordLinkMode? sync = api.DiscordLinkMode.replies,
  bool linksAccounts = true,
  bool isThread = false,
}) => [
  sessionProvider.overrideWithValue(
    api.SessionStore(
      tokens: const api.TokenPair(
        userId: 'me',
        accessToken: 'a',
        refreshToken: 'r',
        accessExpiresAt: 99999999999999,
      ),
    ),
  ),
  channelByIdProvider.overrideWith(
    (ref, id) => Stream.value(_channel(sync, isThread: isThread)),
  ),
  linkingOfferedProvider.overrideWith((ref, origin) => linksAccounts),
  mockApiOverride(
    (request) async => http.Response(
      jsonEncode(switch (request.url.path) {
        '/discord-link' => {'can_reply': canReply},
        '/me/links' => [
          if (hasAccount)
            {'provider': 'discord', 'username': 'ann', 'linked_at': 1},
        ],
        _ => <String, Object?>{},
      }),
      200,
    ),
  ),
];

class _Bar extends StatefulWidget {
  const _Bar(this.message);

  final Message message;

  @override
  State<_Bar> createState() => _BarState();
}

class _BarState extends State<_Bar> {
  bool toDiscord = true;

  @override
  Widget build(BuildContext context) => ReplyBanner(
    key: _barKey,
    message: widget.message,
    onCancel: () {},
    toDiscord: toDiscord,
    onToDiscord: (value) => setState(() => toDiscord = value),
  );
}

Future<void> _pump(
  WidgetTester tester,
  Message message, {
  List<Override>? server,
  double width = 460,
  bool touch = false,
}) async {
  await tester.pumpWidget(
    harness(
      AppTouchTargets(
        enabled: touch,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, child: _Bar(message)),
        ),
      ),
      overrides: server ?? _server(),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await tester.pump();
  }
}

Finder get _toggle => find.bySemanticsLabel(_switch);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a reply to a message from Discord offers it, switched on', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, _parent());
    expect(tester.getSemantics(_toggle), isSemantics(isToggled: true));

    await tester.tap(_toggle);
    await tester.pump();
    expect(tester.getSemantics(_toggle), isSemantics(isToggled: false));
    semantics.dispose();
  });

  testWidgets('the words switch it as well as the switch does', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, _parent());
    await tester.tap(find.text(_switch));
    await tester.pump();
    expect(tester.getSemantics(_toggle), isSemantics(isToggled: false));
    semantics.dispose();
  });

  testWidgets('the keyboard reaches it', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, _parent());
    // The first stop is the switch that mentions the author.
    for (var stop = 0; stop < 2; stop++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(tester.getSemantics(_toggle), isSemantics(isToggled: false));
    expect(find.text('On'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('any other reply says nothing about Discord', (tester) async {
    await _pump(tester, _parent(onDiscord: false));
    expect(find.text(_switch), findsNothing);
    expect(find.text(_link), findsNothing);
  });

  testWidgets('a member without an account is shown the way to link one', (
    tester,
  ) async {
    await _pump(
      tester,
      _parent(),
      server: _server(canReply: false, hasAccount: false),
    );
    expect(find.text(_link), findsOneWidget);
    expect(find.text(_switch), findsNothing);
  });

  testWidgets('whoever cannot write there or link an account sees neither', (
    tester,
  ) async {
    for (final server in [
      _server(canReply: false),
      _server(canReply: false, hasAccount: false, linksAccounts: false),
    ]) {
      await _pump(tester, _parent(), server: server);
      expect(find.text(_link), findsNothing);
      expect(find.text(_switch), findsNothing);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a channel that only listens, or has stopped, offers nothing', (
    tester,
  ) async {
    for (final sync in [api.DiscordLinkMode.fromDiscord, null]) {
      await _pump(tester, _parent(), server: _server(sync: sync));
      expect(find.text(_switch), findsNothing);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a thread offers it unless it is known only to listen', (
    tester,
  ) async {
    for (final (sync, offers) in [
      (null, findsOneWidget),
      (api.DiscordLinkMode.replies, findsOneWidget),
      (api.DiscordLinkMode.fromDiscord, findsNothing),
    ]) {
      await _pump(
        tester,
        _parent(),
        server: _server(sync: sync, isThread: true),
      );
      expect(find.text(_switch), offers, reason: '$sync');
      await tester.pumpWidget(const SizedBox());
    }
  });

  for (final touch in [false, true]) {
    testWidgets('the bar keeps its height (touch: $touch)', (tester) async {
      await _pump(tester, _parent(onDiscord: false), touch: touch);
      final plain = tester.getSize(find.byKey(_barKey)).height;
      await tester.pumpWidget(const SizedBox());
      for (final server in [
        _server(),
        _server(canReply: false, hasAccount: false),
      ]) {
        await _pump(tester, _parent(), server: server, touch: touch);
        expect(tester.getSize(find.byKey(_barKey)).height, plain);
        await tester.pumpWidget(const SizedBox());
      }
    });
  }

  testWidgets('a finger has 44 to hit on a phone, and the name stays', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, _parent(), width: 390, touch: true);
    final target = tester.getSemantics(_toggle).rect.size;
    expect(target.width, greaterThanOrEqualTo(44));
    expect(target.height, greaterThanOrEqualTo(44));
    expect(find.textContaining('Mara'), findsOneWidget);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  test('without an answer the reply is offered', () async {
    final db = SlimmDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        channelByIdProvider.overrideWith((ref, id) => const Stream.empty()),
        mockApiOverride((_) async => http.Response('', 503)),
      ],
    );
    addTearDown(container.dispose);
    expect(
      container.read(discordReplyOfferProvider('c1')),
      DiscordReplyOffer.toSend,
    );
  });
}
