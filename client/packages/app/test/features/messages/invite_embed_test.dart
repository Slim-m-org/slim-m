// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The invite card under a message: which links become one, each state it
/// draws, and that its button goes through the join entry.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/messages/providers/invite_preview.dart';
import 'package:slimm_app/src/features/messages/widgets/invite_embed.dart';
import 'package:slimm_app/src/features/messages/widgets/message_inline.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

const _key = (origin: 'https://other.example', code: 'abc123');
const _community = InviteCommunity(
  name: 'Ridgeline',
  memberCount: 12,
  invitedBy: null,
  usesRemaining: null,
  expiresAt: null,
  description: 'Hikers and climbers',
);

Future<void> _pump(
  WidgetTester tester, {
  required InvitePreview preview,
  bool member = false,
  void Function(Uri, String)? onJoin,
}) async {
  SharedPreferences.setMockInitialValues({});
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        preferencesProvider.overrideWith(
          (ref) => SharedPreferences.getInstance(),
        ),
        inviteMayLoadProvider(_key).overrideWithValue(true),
        invitePreviewProvider(_key).overrideWith((ref) async => preview),
        inviteEmbedMemberProvider(_key.origin).overrideWithValue(member),
        inviteEmbedActionProvider.overrideWithValue((server, code) async {
          onJoin?.call(server, code);
        }),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(body: InviteEmbed(inviteKey: _key)),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

void main() {
  group('detection', () {
    test('finds the shared https form and skips other links', () {
      final urls = extractLinkPreviewUrls(
        'join https://other.example/invite/abc123 or see https://example.com/a',
        invites: true,
      );
      expect(urls, ['https://other.example/invite/abc123']);
      expect(
        extractLinkPreviewUrls(
          'join https://other.example/invite/abc123 or https://example.com/a',
        ),
        ['https://example.com/a'],
      );
    });

    test('a spoilered or angle-bracketed invite gets no card', () {
      expect(
        extractLinkPreviewUrls(
          '||https://other.example/invite/abc123||',
          invites: true,
        ),
        isEmpty,
      );
      expect(
        extractLinkPreviewUrls(
          '<https://other.example/invite/abc123>',
          invites: true,
        ),
        isEmpty,
      );
    });

    test('keys are deduplicated and a bad code is dropped', () {
      final keys = inviteEmbedKeys([
        'https://other.example/invite/abc123',
        'https://other.example/invite/abc123',
        'https://example.com/not-an-invite',
      ]);
      expect(keys, [_key]);
    });

    test('only https or the home origin may be asked for a preview', () {
      final home = Uri.parse('http://localhost:8080');
      expect(mayPreviewFrom(Uri.parse('https://a.example'), home), isTrue);
      expect(mayPreviewFrom(Uri.parse('http://localhost:8080'), home), isTrue);
      expect(mayPreviewFrom(Uri.parse('http://192.168.1.5'), home), isFalse);
    });
  });

  group('card', () {
    testWidgets('a usable invite shows the Space and Join routes to the flow', (
      tester,
    ) async {
      Uri? joined;
      String? joinedCode;
      await _pump(
        tester,
        preview: UsableInvitePreview(_community, Uri.parse(_key.origin)),
        onJoin: (server, code) {
          joined = server;
          joinedCode = code;
        },
      );
      expect(find.text('Ridgeline'), findsOneWidget);
      expect(find.text('Hikers and climbers'), findsOneWidget);
      expect(find.text('12 members'), findsOneWidget);
      await tester.tap(find.text('Join'));
      expect(joined, Uri.parse('https://other.example'));
      expect(joinedCode, 'abc123');
    });

    testWidgets('the online count shows only when the server sent one', (
      tester,
    ) async {
      const withOnline = InviteCommunity(
        name: 'Ridgeline',
        memberCount: 12,
        invitedBy: null,
        usesRemaining: null,
        expiresAt: null,
        onlineCount: 4,
      );
      await _pump(
        tester,
        preview: UsableInvitePreview(withOnline, Uri.parse(_key.origin)),
      );
      expect(find.text('4 online'), findsOneWidget);
      expect(find.text('12 members'), findsOneWidget);
    });

    testWidgets('no online count from an older server draws none', (
      tester,
    ) async {
      await _pump(
        tester,
        preview: UsableInvitePreview(_community, Uri.parse(_key.origin)),
      );
      expect(find.textContaining('online'), findsNothing);
    });

    testWidgets('a Space the viewer already belongs to offers Open', (
      tester,
    ) async {
      await _pump(
        tester,
        preview: UsableInvitePreview(_community, Uri.parse(_key.origin)),
        member: true,
      );
      expect(find.text('Open'), findsOneWidget);
      expect(find.text('Join'), findsNothing);
      expect(find.textContaining('Joined'), findsOneWidget);
    });

    testWidgets('an unusable invite says so and offers no button', (
      tester,
    ) async {
      await _pump(tester, preview: const UnusableInvitePreview());
      expect(find.text('Invite expired or invalid'), findsOneWidget);
      expect(find.text('Join'), findsNothing);
    });

    testWidgets('a failed preview draws nothing', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            preferencesProvider.overrideWith(
              (ref) => SharedPreferences.getInstance(),
            ),
            inviteMayLoadProvider(_key).overrideWithValue(true),
            invitePreviewProvider(
              _key,
            ).overrideWith((ref) async => throw StateError('down')),
          ],
          child: MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            home: const Scaffold(body: InviteEmbed(inviteKey: _key)),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('Join'), findsNothing);
      expect(find.text('Invite expired or invalid'), findsNothing);
    });
  });
}
