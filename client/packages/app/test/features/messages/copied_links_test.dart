// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Links in a copied Space: one to a Discord message opens the copy, and a
/// `[words](address)` stays a link after its author claimed their account.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/messages/providers/author_is_bot.dart';
import 'package:slimm_app/src/features/messages/providers/copied_message.dart';
import 'package:slimm_app/src/features/messages/providers/message_jump.dart';
import 'package:slimm_app/src/features/messages/widgets/message_text.dart';
import 'package:slimm_app/src/features/modules/providers/code_block_runner.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/fake_api.dart';

const _copy = '018f0000-0000-7000-8000-0000000000a9';
const _channel = '018f0000-0000-7000-8000-0000000000c3';
const _link = 'https://discord.com/channels/11/22/33';

class _RecordingJump extends MessageJumpController {
  _RecordingJump(super.ref);

  final jumps = <(String, String)>[];

  @override
  Future<void> jumpTo(String channelId, String messageId) async {
    jumps.add((channelId, messageId));
  }
}

api.SessionStore _signedIn() => api.SessionStore(
  tokens: const api.TokenPair(
    userId: 'u-reader',
    accessToken: 'access',
    refreshToken: 'refresh',
    accessExpiresAt: 1 << 50,
  ),
);

/// Presses the link in a message and says where that led.
Future<({List<(String, String)> jumps, List<Object?> launched})> _press(
  WidgetTester tester, {
  required bool isCopied,
}) async {
  final launched = <Object?>[];
  const launcher = MethodChannel('plugins.flutter.io/url_launcher');
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(launcher, (call) async {
    if (call.method == 'launch') launched.add((call.arguments as Map)['url']);
    return true;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
  final router = GoRouter(
    initialLocation: Routes.channel('c-here'),
    routes: [
      GoRoute(
        path: Routes.channelPattern,
        builder: (context, state) => const Scaffold(
          body: MessageBody(content: _link, knownUsernames: {}),
        ),
      ),
    ],
  );
  final container = ProviderContainer(
    overrides: [
      codeBlockRunnerProvider.overrideWith((ref) async => const []),
      messageJumpProvider.overrideWith(_RecordingJump.new),
      sessionProvider.overrideWithValue(_signedIn()),
      mockApiOverride((request) async {
        if (!isCopied || request.url.path != '/copied-messages/33') {
          return http.Response('{}', 404);
        }
        return http.Response(
          jsonEncode({'channel_id': _channel, 'message_id': _copy}),
          200,
          headers: const {'content-type': 'application/json'},
        );
      }),
    ],
  );
  addTearDown(container.dispose);
  final jump = container.read(messageJumpProvider.notifier) as _RecordingJump;
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: router,
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tapOnText(find.textRange.ofSubstring('discord.com'));
  await tester.pump();
  return (jumps: jump.jumps, launched: launched);
}

void main() {
  test('what is an address of one Discord message', () {
    for (final url in [
      _link,
      'https://ptb.discord.com/channels/11/22/33',
      'https://canary.discord.com/channels/11/22/33/',
      'https://discordapp.com/channels/11/22/33',
    ]) {
      expect(discordMessageNumber(url), '33', reason: url);
    }
    for (final url in [
      'https://discord.com/channels/11/22',
      'https://discord.com/channels/@me/22/33',
      'https://evildiscord.com/channels/11/22/33',
      'https://discord.com.evil.example/channels/11/22/33',
    ]) {
      expect(discordMessageNumber(url), isNull, reason: url);
    }
  });

  testWidgets('a link to a copied message opens the copy', (tester) async {
    final led = await _press(tester, isCopied: true);
    expect(led.jumps, [(_channel, _copy)]);
    expect(led.launched, isEmpty);
  });

  testWidgets('one with no copy to see stays a link to Discord', (
    tester,
  ) async {
    final led = await _press(tester, isCopied: false);
    expect(led.jumps, isEmpty);
    expect(led.launched, [_link]);
  });

  test('a link scrolled back into view is not asked about again', () async {
    final asked = <String>[];
    var failing = false;
    final container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWithValue(_signedIn()),
        mockApiOverride((request) async {
          asked.add(request.url.path);
          return http.Response('{}', failing ? 500 : 404);
        }),
      ],
    );
    addTearDown(container.dispose);
    Future<void> draw(String number) async {
      final row = container.listen(copiedMessageProvider(number), (_, _) {});
      await container.read(copiedMessageProvider(number).future);
      row.close();
      await container.pump();
    }

    await draw('44');
    await draw('44');
    expect(asked, hasLength(1));
    failing = true;
    asked.clear();
    await draw('55');
    await draw('55');
    expect(asked, hasLength(2), reason: 'a failure is not kept');
  });

  test('what is older than its author was copied, and may mask a link', () {
    final container = ProviderContainer(
      overrides: [
        batchProfilesControllerProvider.overrideWith(
          (ref) => BatchProfilesController(ref)
            ..state = {
              'u1': const api.UserProfile(
                id: 'u1',
                username: 'ada',
                displayName: 'Ada',
                createdAt: 1000,
              ),
            },
        ),
      ],
    );
    addTearDown(container.dispose);
    bool masks(int? at) =>
        container.read(writesMaskedLinksProvider((authorId: 'u1', at: at)));
    expect(masks(999), isTrue);
    expect(masks(1000), isFalse, reason: 'written here');
    expect(masks(null), isFalse, reason: 'still being sent');
  });
}
