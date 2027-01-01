// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Pressing an invite link in the installed app: a link to a server known to
/// be a Space stays in the app, any other goes to the browser.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_note_taps.dart';
import 'package:slimm_app/src/features/messages/providers/invite_preview.dart';
import 'package:slimm_app/src/features/messages/widgets/embed_card.dart';
import 'package:slimm_app/src/features/messages/widgets/message_buttons.dart';
import 'package:slimm_app/src/features/messages/widgets/message_text.dart';
import 'package:slimm_app/src/features/modules/providers/code_block_runner.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';

const _home = 'https://home.example';
const _launcher = MethodChannel('plugins.flutter.io/url_launcher');

/// Everything else that somebody can write a link into, each with the words `press`.
final _places = <String, Widget Function(String url)>{
  'a button of a bot': (url) => MessageButtons(
    channelId: 'c1',
    messageId: 'm1',
    rows: [
      api.ComponentRow(
        buttons: [
          api.MessageButton(
            label: 'press',
            style: api.ComponentButtonStyle.link,
            url: url,
          ),
        ],
      ),
    ],
  ),
  'the title of a card': (url) => EmbedCard(
    embed: api.Embed(title: 'press', url: url),
  ),
  'the author of a card': (url) => EmbedCard(
    embed: api.Embed(title: 'Card', authorName: 'press', authorUrl: url),
  ),
  'a note on the canvas': (url) => Consumer(
    builder: (context, ref, _) => TextButton(
      onPressed: () => openNoteLink(context, ref, url),
      child: const Text('press'),
    ),
  ),
};

/// Presses the link [url], in a message or [place]; gives what the app and what the browser got.
Future<({List<String> app, List<String> browser})> _press(
  WidgetTester tester,
  String url, {
  Widget Function(String url)? place,
  Set<String> members = const {},
  InvitePreview? shown,
}) async {
  final app = <String>[];
  final browser = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_launcher, (
    call,
  ) async {
    final arguments = call.arguments;
    browser.add(arguments is Map ? '${arguments['url']}' : '$arguments');
    return true;
  });
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _launcher,
      null,
    ),
  );
  final container = ProviderContainer(
    overrides: [
      codeBlockRunnerProvider.overrideWith((ref) async => const []),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      serverUrlProvider.overrideWithValue(Uri.parse(_home)),
      inviteEmbedMemberProvider.overrideWith(
        (ref, origin) => members.contains(origin),
      ),
      if (shown != null)
        invitePreviewProvider.overrideWith((ref, key) async => shown),
      inviteEmbedActionProvider.overrideWithValue(
        (server, code) async => app.add('$server $code'),
      ),
    ],
  );
  addTearDown(container.dispose);
  if (shown != null) {
    final key = inviteEmbedKeys([url]).single;
    container.read(shownInvitesProvider.notifier).state = {key};
    final card = container.listen(invitePreviewProvider(key), (_, _) {});
    addTearDown(card.close);
    await tester.pump();
  }
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body:
              place?.call(url) ??
              MessageBody(content: 'come $url', knownUsernames: const {}),
        ),
      ),
    ),
  );
  await pumpFrames(tester);
  if (place == null) {
    _linkIn(tester, url).onTap!();
  } else {
    await tester.tap(find.text('press'));
  }
  await pumpFrames(tester);
  // Taken down here, so that what the buttons listened to is let go of before the test ends.
  await tester.pumpWidget(const SizedBox());
  await tester.pump(Duration.zero);
  return (app: app, browser: browser);
}

TapGestureRecognizer _linkIn(WidgetTester tester, String url) {
  TapGestureRecognizer? found;
  for (final text in tester.widgetList<RichText>(
    find.textContaining(url, findRichText: true),
  )) {
    text.text.visitChildren((span) {
      if (span is TextSpan && span.text == url) {
        found = span.recognizer as TapGestureRecognizer?;
      }
      return found == null;
    });
  }
  return found!;
}

final _usable = UsableInvitePreview(
  const api.InviteCommunity(
    name: 'Ridgeline',
    memberCount: 12,
    invitedBy: null,
    usesRemaining: null,
    expiresAt: null,
  ),
  Uri.parse('https://other.example'),
);

void main() {
  testWidgets('an invite to a Space with an account here stays in the app', (
    tester,
  ) async {
    const url = '$_home/invite/abc123';
    final got = await _press(tester, url, members: {_home});
    expect(got.app, ['$_home abc123']);
    expect(got.browser, isEmpty);
  });

  for (final MapEntry(key: name, value: place) in _places.entries) {
    testWidgets('the same from $name, and any other link still leaves', (
      tester,
    ) async {
      const url = '$_home/invite/abc123';
      final got = await _press(tester, url, place: place, members: {_home});
      expect(got.app, ['$_home abc123']);
      expect(got.browser, isEmpty);

      const elsewhere = 'https://discord.example/invite/abc123';
      final left = await _press(
        tester,
        elsewhere,
        place: place,
        members: {_home},
      );
      expect(left.app, isEmpty);
      expect(left.browser, [elsewhere]);
    });
  }

  testWidgets('so does one whose card has shown that it is a Space', (
    tester,
  ) async {
    final got = await _press(
      tester,
      'https://other.example/invite/abc123',
      shown: _usable,
    );
    expect(got.app, ['https://other.example abc123']);
    expect(got.browser, isEmpty);
  });

  testWidgets('an address that only looks like an invite goes to the browser', (
    tester,
  ) async {
    const url = 'https://discord.example/invite/abc123';
    for (final shown in [null, const UnusableInvitePreview()]) {
      final got = await _press(tester, url, shown: shown, members: {_home});
      expect(got.app, isEmpty);
      expect(got.browser, [url]);
    }
  });

  testWidgets('an ordinary link to the own Space goes to the browser', (
    tester,
  ) async {
    final got = await _press(tester, '$_home/privacy', members: {_home});
    expect(got.app, isEmpty);
    expect(got.browser, ['$_home/privacy']);
  });
}
