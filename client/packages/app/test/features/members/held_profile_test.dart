// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a screen already knows about an account shows on its first frame: no
/// round bot or "Someone" for one frame, and nobody stays gone once let in.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/person_name.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile_sections.dart';
import 'package:slimm_app/src/features/members/widgets/user_avatar.dart';
import 'package:slimm_app/src/features/settings/screens/admin/bot_row_line.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _bot = api.UserProfile(
  id: 'bot',
  username: 'helper',
  displayName: 'Helper',
  createdAt: 0,
  isBot: true,
);

ProviderContainer _container({
  Set<String> hidden = const {},
  List<Override> more = const [],
}) {
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      mockApiOverride(
        (request) async => http.Response(
          jsonEncode([
            if (request.url.path == '/users' && !hidden.contains('bot'))
              {
                'id': 'bot',
                'username': 'helper',
                'display_name': 'Helper',
                'created_at': 0,
                'is_bot': true,
              },
          ]),
          200,
          headers: {'content-type': 'application/json'},
        ),
      ),
      ...more,
    ],
  );
  addTearDown(container.dispose);
  return container;
}

Widget _app(ProviderContainer container, Widget child) =>
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(body: child),
      ),
    );

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

final _avatarOfHelper = find.byWidgetPredicate(
  (w) => w is AppAvatar && w.name == 'Helper',
);

AppAvatarShape _shape(WidgetTester tester) =>
    tester.widget<AppAvatar>(_avatarOfHelper).shape;

void main() {
  testWidgets('a held bot is square and named on its first frame', (
    tester,
  ) async {
    final container = _container();
    const avatar = UserAvatar(name: 'Helper', userId: 'bot');
    await tester.pumpWidget(_app(container, avatar));
    await _settle(tester);
    await tester.pumpWidget(_app(container, const SizedBox()));
    await tester.pump(const Duration(milliseconds: 100));

    final names = <String>[];
    await tester.pumpWidget(
      _app(
        container,
        Column(
          children: [
            avatar,
            Consumer(
              builder: (_, ref, _) {
                names.add(watchPersonName(ref, 'bot'));
                return const SizedBox();
              },
            ),
          ],
        ),
      ),
    );

    expect(_shape(tester), AppAvatarShape.square);
    expect(names.first, 'Helper');
  });

  final unanswered = [
    userProfileProvider.overrideWith(
      (ref, id) => Completer<api.UserProfile?>().future,
    ),
  ];

  testWidgets('the Settings bot row knows it is a bot without asking', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _container(more: unanswered),
        const BotRowLine(
          bot: api.Bot(
            userId: 'bot',
            username: 'helper',
            displayName: 'Helper',
            createdAt: 0,
            permissions: 0,
          ),
          kebab: SizedBox(),
        ),
      ),
    );

    expect(_shape(tester), AppAvatarShape.square);
  });

  testWidgets('the profile card cuts a square out for a bot without asking', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _container(more: unanswered),
        const MemberProfileHeader(
          profile: _bot,
          isSelf: false,
          inCallTogether: false,
        ),
      ),
    );

    final frame = find.ancestor(
      of: _avatarOfHelper,
      matching: find.byWidgetPredicate(
        (w) =>
            w is DecoratedBox && (w.decoration as BoxDecoration).border != null,
      ),
    );
    final decoration =
        tester.widget<DecoratedBox>(frame.first).decoration as BoxDecoration;
    expect(decoration.shape, BoxShape.rectangle);
  });

  testWidgets('somebody let in after being asked for is named', (tester) async {
    final live = StreamController<api.ServerEvent>.broadcast();
    addTearDown(live.close);
    final hidden = {'bot'};
    var name = '';
    await tester.pumpWidget(
      _app(
        _container(
          hidden: hidden,
          more: [liveEventsProvider.overrideWithValue(live.stream)],
        ),
        Consumer(
          builder: (_, ref, _) {
            name = watchPersonName(ref, 'bot');
            return const SizedBox();
          },
        ),
      ),
    );
    await _settle(tester);
    expect(name, deletedUserName);

    hidden.clear();
    live.add(const api.MemberJoined(userId: 'bot'));
    await _settle(tester);

    expect(name, 'Helper');
  });
}
