// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Decision 0004: a non-human author gets a square avatar. Settings draws a
/// bot that way; chat, the member list and the quick switcher should too.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/widgets/member_pane.dart';
import 'package:slimm_app/src/features/messages/widgets/author_avatar.dart';
import 'package:slimm_app/src/features/palette/widgets/palette_person_body.dart';
import 'package:slimm_app/src/features/settings/screens/admin/role_holder_avatar.dart';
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

final Map<String, Widget Function(BuildContext)> _surfaces = {
  'a role holder in Settings': (context) => roleHolderAvatar(context, _bot),
  'the author of a message': (_) => const AuthorAvatar(
    author: (
      userId: 'bot',
      name: 'Helper',
      spoken: 'Helper',
      picture: null,
      profile: _bot,
    ),
    size: 32,
  ),
  'the member list': (_) => const AppMemberPane(channelId: 'c1'),
  'the quick switcher': (_) =>
      const PalettePersonBody(member: _bot, label: 'Helper', query: ''),
};

void main() {
  for (final MapEntry(key: name, value: build) in _surfaces.entries) {
    testWidgets('$name draws a bot square', (tester) async {
      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
          sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
          mockApiOverride(
            (request) async => http.Response(
              const {'/members', '/users'}.contains(request.url.path)
                  ? '[{"id":"bot","username":"helper","display_name":"Helper",'
                        '"created_at":0,"is_bot":true}]'
                  : '{}',
              200,
              headers: {'content-type': 'application/json'},
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTheme(Brightness.dark, AppTokens.dark),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(width: 300, child: Builder(builder: build)),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final shapes = [
        for (final avatar in tester.widgetList<AppAvatar>(
          find.byWidgetPredicate((w) => w is AppAvatar && w.name == 'Helper'),
        ))
          avatar.shape,
      ];
      expect(shapes, [AppAvatarShape.square]);
    });
  }
}
