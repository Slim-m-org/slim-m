// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Invite a friend": offered to a member only while the Space allows it, and
/// the sheet it opens. The link is there at once, says who it lets in and until
/// when, and a new choice makes a link that fits it.
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/invite_terms.dart';
import 'package:slimm_app/src/features/members/widgets/invite_friend.dart';
import 'package:slimm_app/src/features/members/widgets/member_pane.dart';
import 'package:slimm_app/src/features/members/widgets/member_pane_header.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/channels/widgets/space_menu_button.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

class _FakeSharer implements InviteSharer {
  _FakeSharer({required this.canShare});

  @override
  final bool canShare;
  final shared = <String>[];
  bool fail = false;

  @override
  Future<void> share(String link) async {
    if (fail) throw PlatformException(code: 'share-failed');
    shared.add(link);
  }
}

class _World {
  _World({
    required int permissions,
    required bool membersCanInvite,
    bool canShare = true,
  }) : sharer = _FakeSharer(canShare: canShare) {
    container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        storeProvider.overrideWith((ref) async {
          final db = SlimmDatabase(NativeDatabase.memory());
          ref.onDispose(db.close);
          return MessageStore(db);
        }),
        inviteSharerProvider.overrideWithValue(sharer),
        mockApiOverride((request) async {
          switch (request.url.path) {
            case '/me':
              return _json({
                'id': 'self',
                'username': 'self',
                'display_name': 'Self',
                'created_at': 0,
                'permissions': permissions,
              });
            case '/version':
              return _json({
                'name': 'slim-m',
                'version': '1.0.0',
                'protocol': 1,
                'members_can_invite': membersCanInvite,
              });
            case '/invites' when request.method == 'POST':
              final asked = jsonDecode(request.body) as Map<String, dynamic>;
              created.add(asked);
              if (failCreate) return http.Response('{"error":"down"}', 500);
              final code = 'code${created.length}';
              final hold = holdInvite;
              holdInvite = null;
              await hold?.future;
              final live = asked['reuse'] == true ? stale : null;
              return _json({
                'code': live == null ? code : 'stale',
                'max_uses': asked['max_uses'],
                'uses': 0,
                'expires_at': live != null
                    ? DateTime.now().add(live).millisecondsSinceEpoch
                    : asked['expires_at'] ??
                          (permissions == 0
                              ? DateTime.now()
                                    .add(const Duration(days: 1))
                                    .millisecondsSinceEpoch
                              : null),
                'created_at': 0,
                'revoked': false,
                'usable': true,
              });
            case '/notification-preferences/channels':
            case '/presence':
              return http.Response('[]', 200);
          }
          return http.Response('[]', 200);
        }),
      ],
    );
  }

  final _FakeSharer sharer;

  /// Keeps the next answer back until it completes.
  Completer<void>? holdInvite;

  /// The time left on a live link an older server hands back whatever was asked.
  Duration? stale;
  bool failCreate = false;
  final created = <Map<String, dynamic>>[];
  late final ProviderContainer container;

  Future<void> pump(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(body: child),
        ),
      ),
    );
    container.read(meProvider);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }
}

http.Response _json(Map<String, dynamic> body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

Widget get _menu =>
    const Align(alignment: Alignment.topRight, child: SpaceMenuButton());

/// The members header's button, without the pane's roster and timers behind it.
Widget get _header => Consumer(
  builder: (context, ref, _) => MemberPaneHeader(
    count: 1,
    onInvite: watchCanInviteFriend(ref) ? () => inviteAFriend(context) : null,
  ),
);

Finder _button(String label) => find.widgetWithText(AppButton, label);

String _link(WidgetTester tester) => tester
    .widget<AppInput>(
      find.byWidgetPredicate(
        (w) => w is AppInput && w.semanticLabel == 'Invite link',
      ),
    )
    .controller!
    .text;

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(find.bySemanticsLabel('Space menu'));
  await pumpFrames(tester, frames: 20);
}

Future<void> _openSheet(WidgetTester tester) async {
  await tester.tap(find.bySemanticsLabel('Invite a friend'));
  await pumpFrames(tester, frames: 20);
}

Future<void> _choose(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await pumpFrames(tester, frames: 20);
}

Duration _asked(Map<String, dynamic> body) => Duration(
  milliseconds:
      (body['expires_at'] as int) - DateTime.now().millisecondsSinceEpoch,
);

void main() {
  Future<_World> open(
    WidgetTester tester, {
    int permissions = 0,
    bool canShare = true,
    void Function(_World world)? before,
  }) async {
    final world = _World(
      permissions: permissions,
      membersCanInvite: true,
      canShare: canShare,
    );
    addTearDown(world.container.dispose);
    before?.call(world);
    await world.pump(tester, _header);
    await _openSheet(tester);
    return world;
  }

  testWidgets('a member gets a link for one person until tomorrow, and may '
      'change both within what the server allows', (tester) async {
    final world = await open(tester);

    expect(world.created.single['max_uses'], 1);
    expect(
      world.created.single.containsKey('expires_at'),
      isFalse,
      reason: 'the server stamps a member invite with its own day',
    );
    expect(_link(tester), endsWith('/invite/code1'));
    expect(find.text('Works for one person, until tomorrow.'), findsOneWidget);
    expect(find.text('Everybody'), findsNothing);
    expect(find.text('Always'), findsNothing);

    await _choose(tester, '10 people');
    await _choose(tester, '7 days');

    expect(world.created.last['max_uses'], 10);
    expect(_asked(world.created.last), lessThan(const Duration(days: 7)));
    expect(_asked(world.created.last), greaterThan(const Duration(days: 6)));
    expect(find.textContaining('Works for 10 people, until '), findsOneWidget);
    expect(_link(tester), endsWith('/invite/code3'));
  });

  testWidgets('with CREATE_INVITE the link is for everybody for a week', (
    tester,
  ) async {
    final world = await open(tester, permissions: Perm.createInvite);

    expect(world.created.single['max_uses'], isNull);
    expect(world.created.single['reuse'], true);
    expect(
      _asked(world.created.single).inMinutes,
      closeTo(const Duration(days: 7).inMinutes, 2),
    );
    expect(find.textContaining('Works for everybody, until '), findsOneWidget);

    await _choose(tester, 'Always');
    expect(world.created.last.containsKey('expires_at'), isFalse);
    expect(
      find.text('Works for everybody, until you revoke it.'),
      findsOneWidget,
    );
  });

  testWidgets('sharing hands over the link on screen', (tester) async {
    final world = await open(tester);
    await tester.tap(_button('Share link'));
    await pumpFrames(tester);

    expect(world.sharer.shared.single, _link(tester));
    expect(_button('Copy link'), findsOneWidget);
  });

  testWidgets('where nothing can be shared, copying is the main button and '
      'says when it is done', (tester) async {
    final copied = <String>[];
    _mockClipboard(tester, (text) => copied.add(text));
    await open(tester, canShare: false);

    expect(_button('Share link'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpFrames(tester);

    expect(copied.single, _link(tester), reason: 'the button had the focus');
    expect(_button('Copied'), findsOneWidget);
  });

  testWidgets('a live link that ends too soon is replaced, on a server that '
      'reuses it whatever is left', (tester) async {
    final world = await open(
      tester,
      permissions: Perm.createInvite,
      before: (world) => world.stale = const Duration(hours: 3),
    );

    expect(world.created, hasLength(2));
    expect(world.created.last['reuse'], isNot(true));
    expect(_link(tester), endsWith('/invite/code2'));
  });

  testWidgets('an answer to an earlier choice never shows under a later one', (
    tester,
  ) async {
    final world = await open(tester);
    final held = Completer<void>();
    world.holdInvite = held;
    await _choose(tester, '5 people');
    expect(_link(tester), isEmpty);
    expect(tester.widget<AppButton>(_button('Share link')).disabled, isTrue);

    await _choose(tester, '10 people');
    expect(_link(tester), endsWith('/invite/code3'));
    held.complete();
    await pumpFrames(tester);

    expect(_link(tester), endsWith('/invite/code3'));
    expect(find.text('Works for 10 people, until tomorrow.'), findsOneWidget);
  });

  testWidgets('a refused link says so and Retry makes one', (tester) async {
    final world = await open(tester, before: (w) => w.failCreate = true);
    expect(find.text('Could not create the invite.'), findsOneWidget);

    world.failCreate = false;
    await tester.tap(find.text('Retry'));
    await pumpFrames(tester, frames: 20);

    expect(find.text('Could not create the invite.'), findsNothing);
    expect(_link(tester), endsWith('/invite/code2'));
  });

  testWidgets('a share sheet that throws says so and keeps the link', (
    tester,
  ) async {
    final world = await open(tester, before: (w) => w.sharer.fail = true);
    await tester.tap(_button('Share link'));
    await pumpFrames(tester);
    expect(find.text('Could not share the invite.'), findsOneWidget);

    world.sharer.fail = false;
    await tester.tap(_button('Share link'));
    await pumpFrames(tester);
    expect(world.created, hasLength(1));
    expect(world.sharer.shared.single, _link(tester));
  });

  testWidgets('a clipboard that throws says so', (tester) async {
    _mockClipboard(
      tester,
      (_) => throw PlatformException(code: 'clipboard-failed'),
    );
    await open(tester, canShare: false);
    await tester.tap(_button('Copy link'));
    await pumpFrames(tester);

    expect(find.text('Could not copy the invite link.'), findsOneWidget);
    expect(_link(tester), isNotEmpty, reason: 'it can be selected by hand');
    expect(_button('Copied'), findsNothing);
  });

  testWidgets('without the permission or the Space setting there is no '
      'Invite a friend', (tester) async {
    final world = _World(permissions: 0, membersCanInvite: false);
    addTearDown(world.container.dispose);
    await world.pump(tester, const AppMemberPane(channelId: null));

    expect(find.bySemanticsLabel('Invite a friend'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    world.container.dispose();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('the Space menu has no invite entry of its own', (tester) async {
    final world = _World(
      permissions: Perm.createInvite,
      membersCanInvite: true,
    );
    addTearDown(world.container.dispose);
    await world.pump(tester, _menu);
    await _openMenu(tester);

    expect(find.text('Saved messages'), findsOneWidget);
    expect(find.text('Invite a friend'), findsNothing);
  });

  testWidgets('a member who may only invite can open their invites from the '
      'Space menu', (tester) async {
    final world = _World(permissions: 0, membersCanInvite: true);
    addTearDown(world.container.dispose);
    await world.pump(tester, _menu);
    await _openMenu(tester);

    expect(find.text('My invites'), findsOneWidget);
  });

  testWidgets('someone with Space settings finds invites there, and '
      'CREATE_INVITE alone is enough to invite', (tester) async {
    final world = _World(
      permissions: Perm.createInvite,
      membersCanInvite: false,
    );
    addTearDown(world.container.dispose);
    await world.pump(tester, _menu);
    await _openMenu(tester);
    expect(find.text('My invites'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await world.pump(tester, const AppMemberPane(channelId: null));
    expect(find.bySemanticsLabel('Invite a friend'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    world.container.dispose();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('the member list button opens the window and copies nothing '
      'until Copy link is pressed', (tester) async {
    final copied = <String>[];
    _mockClipboard(tester, copied.add);
    final world = _World(
      permissions: Perm.createInvite,
      membersCanInvite: true,
      canShare: false,
    );
    addTearDown(world.container.dispose);
    await world.pump(tester, const AppMemberPane(channelId: null));

    await _openSheet(tester);
    expect(world.created, hasLength(1));
    expect(_link(tester), endsWith('/invite/code1'));
    expect(copied, isEmpty);
    expect(_button('Copied'), findsNothing);

    await tester.tap(_button('Copy link'));
    await pumpFrames(tester);
    expect(copied, [_link(tester)]);

    await tester.pumpWidget(const SizedBox());
    world.container.dispose();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('the two header buttons are the same size, spaced and inset like '
      'the channel header\'s', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: AppMemberPane.width,
              child: MemberPaneHeader(
                count: 15,
                onInvite: () {},
                onStartSelecting: () {},
              ),
            ),
          ),
        ),
      ),
    );

    Rect box(String label) => tester.getRect(
      find.widgetWithIcon(
        AppIconButton,
        label == 'invite' ? AppIcons.invite : AppIcons.shield,
      ),
    );
    final invite = box('invite');
    final shield = box('shield');
    expect(invite.size, shield.size);
    expect(invite.center.dy, shield.center.dy);
    expect(shield.left - invite.right, AppSpacing.s4);
    expect(AppMemberPane.width - shield.right, AppSizes.paneGutter);
  });

  group('the sentence under the link', () {
    final now = DateTime(2026, 12, 25, 22);
    String said(Duration? left, {int? people}) => inviteSummary(
      api.Invite.fromJson({
        'code': 'c',
        'max_uses': people,
        'uses': 0,
        'expires_at': left == null
            ? null
            : now.add(left).millisecondsSinceEpoch,
        'created_at': 0,
        'revoked': false,
        'usable': true,
      }),
      now: now,
      use24Hour: true,
      dateLabel: (day) => 'day ${day.day}',
    );

    test('names the day the way a person would', () {
      expect(said(null), 'Works for everybody, until you revoke it.');
      expect(
        said(const Duration(hours: 1), people: 1),
        'Works for one person, until 23:00.',
      );
      expect(
        said(const Duration(hours: 3), people: 5),
        'Works for 5 people, until tomorrow.',
      );
      expect(
        said(const Duration(days: 5)),
        'Works for everybody, until day 30.',
      );
    });
  });
}

void _mockClipboard(WidgetTester tester, void Function(String text) onSet) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      onSet((call.arguments as Map)['text'] as String);
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
}
