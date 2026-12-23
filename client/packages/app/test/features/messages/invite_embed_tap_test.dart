// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which invite hosts are asked for a preview by themselves, and which wait
/// for a tap. Every case counts the requests on the wire.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/invite_preview.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras_model.dart';
import 'package:slimm_app/src/features/messages/providers/media_preferences.dart';
import 'package:slimm_app/src/features/messages/widgets/invite_embed.dart';
import 'package:slimm_app/src/features/messages/widgets/message_inline.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';
import 'message_row_harness.dart';

const _foreign = 'https://other.example/invite/abc123';
const _home = 'https://home.example';
const _show = 'Show invite';

class _Wire {
  final requests = <http.BaseRequest>[];
  bool failing = false;

  List<String> get urls => [for (final r in requests) '${r.url}'];

  late final client = MockClient((request) async {
    requests.add(request);
    if (failing) return http.Response('down', 500);
    if (request.url.path.endsWith('/icon')) {
      return http.Response.bytes(const [1, 2, 3], 200);
    }
    return http.Response(
      jsonEncode({
        'usable': true,
        'community': {
          'name': 'Ridgeline',
          'member_count': 12,
          'icon_updated_at': 5,
        },
      }),
      200,
      headers: {'content-type': 'application/json'},
    );
  });
}

ProviderContainer _container(
  _Wire wire, {
  Set<String> members = const {},
  void Function(Uri, String)? onJoin,
}) {
  SharedPreferences.setMockInitialValues({});
  final container = ProviderContainer(
    overrides: [
      preferencesProvider.overrideWith(
        (ref) => SharedPreferences.getInstance(),
      ),
      serverUrlProvider.overrideWithValue(Uri.parse(_home)),
      probeApiProvider.overrideWithValue(
        (baseUrl) => api.SlimmApi(
          baseUrl: baseUrl,
          httpClient: wire.client,
          unvouched: true,
        ),
      ),
      inviteEmbedMemberProvider.overrideWith(
        (ref, origin) => members.contains(origin),
      ),
      inviteEmbedActionProvider.overrideWithValue((server, code) async {
        onJoin?.call(server, code);
      }),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

Future<void> _pump(
  WidgetTester tester,
  ProviderContainer container,
  Widget child,
) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(body: child),
      ),
    ),
  );
  await pumpFrames(tester);
}

Widget _list(String url) => InviteEmbedList(urls: [url]);

Widget _row({
  bool removed = false,
  MessageExtras extras = MessageExtras.empty,
}) => MessageRow(
  message: Message(
    id: 'm1',
    channelId: 'c1',
    authorId: 'author-1',
    authorDisplayName: 'Priya',
    seq: 5,
    content: '$_foreign $_home/invite/abc123',
    createdAt: 1700000000000,
    editedAt: null,
    pending: false,
    failed: false,
    failureReason: null,
    linkPreviewsRemoved: removed,
  ),
  extras: extras,
  grouped: false,
  showNewDivider: false,
  knownUsernames: const {},
  actions: noActions,
  editing: false,
  callbacks: MessageRowCallbacks(
    onRetry: noop,
    onDiscard: noop,
    onPickReaction: (_) {},
    onReactionTap: (_) {},
    onVote: (_) {},
    onSubmitEdit: (_) {},
    onCancelEdit: noop,
  ),
);

void main() {
  testWidgets('another server is asked nothing until Show invite is tapped', (
    tester,
  ) async {
    final wire = _Wire();
    Uri? joined;
    await _pump(
      tester,
      _container(wire, onJoin: (server, _) => joined = server),
      _list(_foreign),
    );
    expect(wire.urls, isEmpty);
    expect(find.text('other.example'), findsOneWidget);
    expect(find.text('Ridgeline'), findsNothing);

    await tester.tap(find.text(_show));
    await pumpFrames(tester);
    expect(wire.urls, [
      'https://other.example/invites/abc123/check',
      'https://other.example/invites/abc123/icon',
    ]);
    expect(wire.requests.map((r) => r.followRedirects), everyElement(isFalse));
    expect(find.text('Ridgeline'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Join'));
    expect(joined, Uri.parse('https://other.example'));
  });

  testWidgets('a tap is remembered when the card comes back', (tester) async {
    final wire = _Wire();
    final container = _container(wire);
    await _pump(tester, container, _list(_foreign));
    await tester.tap(find.text(_show));
    await pumpFrames(tester);

    await _pump(tester, container, const SizedBox());
    await _pump(tester, container, _list(_foreign));
    expect(find.text(_show), findsNothing);
    expect(find.text('Ridgeline'), findsOneWidget);
    expect(wire.urls.where((u) => u.endsWith('/check')), hasLength(1));
  });

  testWidgets('a tap shows one invite, not the next one from that server', (
    tester,
  ) async {
    final wire = _Wire();
    await _pump(
      tester,
      _container(wire),
      const InviteEmbedList(
        urls: [_foreign, 'https://other.example/invite/zzz999'],
      ),
    );
    await tester.tap(find.text(_show).first);
    await pumpFrames(tester);
    expect(wire.urls.where((u) => u.contains('zzz999')), isEmpty);
    expect(find.text(_show), findsOneWidget);
  });

  testWidgets('the button is reachable and pressable from the keyboard', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final wire = _Wire();
    await _pump(tester, _container(wire), _list(_foreign));
    expect(
      find.bySemanticsLabel('Show invite from other.example'),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpFrames(tester);
    expect(wire.urls, contains('https://other.example/invites/abc123/check'));
    handle.dispose();
  });

  for (final (name, url) in [
    ('this deployment', '$_home/invite/abc123'),
    ('this deployment in capitals', 'HTTPS://HOME.EXAMPLE/invite/abc123'),
    ('this deployment with the default port', '$_home:443/invite/abc123'),
    ('a server with an account', 'https://joined.example/invite/abc123'),
  ]) {
    testWidgets('$name loads by itself', (tester) async {
      final wire = _Wire();
      await _pump(
        tester,
        _container(wire, members: {'https://joined.example'}),
        _list(url),
      );
      expect(wire.urls.where((u) => u.endsWith('/check')), hasLength(1));
      expect(find.text(_show), findsNothing);
      expect(find.text('Ridgeline'), findsOneWidget);
    });
  }

  for (final (url, shown) in [
    ('https://home.example:8443/invite/abc123', 'home.example:8443'),
    ('https://home.example@other.example/invite/abc123', 'other.example'),
    ('https://home.example.other.example/invite/abc123', null),
    ('https://home.example./invite/abc123', null),
    ('https://h\u043eme.example/invite/abc123', 'h%d0%beme.example'),
  ]) {
    testWidgets('$url waits for a tap', (tester) async {
      final wire = _Wire();
      await _pump(tester, _container(wire), _list(url));
      expect(wire.urls, isEmpty);
      expect(find.text(_show), findsOneWidget);
      if (shown != null) expect(find.text(shown), findsOneWidget);
    });
  }

  testWidgets('http to another host offers nothing and sends nothing', (
    tester,
  ) async {
    final wire = _Wire();
    await _pump(
      tester,
      _container(wire),
      _list('http://home.example/invite/abc123'),
    );
    expect(wire.urls, isEmpty);
    expect(find.text(_show), findsNothing);
  });

  for (final url in [
    'https://[::1]/invite/abc123',
    'https://[2001:db8::443]:8443/invite/abc123',
    'https://other.example/invite/%ff',
    'https://%ff.example/invite/abc123',
  ]) {
    testWidgets('$url draws no error and sends nothing', (tester) async {
      final wire = _Wire();
      await _pump(
        tester,
        _container(wire),
        InviteEmbedList(urls: extractLinkPreviewUrls(url, invites: true)),
      );
      expect(tester.takeException(), isNull);
      expect(wire.urls, isEmpty);
    });
  }

  test('reading the preview without a tap sends nothing', () async {
    final wire = _Wire();
    final container = _container(wire);
    const key = (origin: 'https://other.example', code: 'abc123');
    final subscription = container.listen(
      invitePreviewProvider(key),
      (_, _) {},
      onError: (_, _) {},
    );
    addTearDown(subscription.close);
    await expectLater(
      container.read(invitePreviewProvider(key).future),
      throwsStateError,
    );
    expect(wire.urls, isEmpty);
  });

  testWidgets('a failure after a tap says so and can be tried again', (
    tester,
  ) async {
    final wire = _Wire()..failing = true;
    await _pump(tester, _container(wire), _list(_foreign));
    await tester.tap(find.text(_show));
    await pumpFrames(tester);
    expect(find.text('Could not load this invite'), findsOneWidget);
    expect(wire.urls, hasLength(1));

    wire.failing = false;
    await tester.tap(find.text('Try again'));
    await pumpFrames(tester);
    expect(find.text('Ridgeline'), findsOneWidget);
  });

  testWidgets('hiding link previews leaves no card and no request', (
    tester,
  ) async {
    final wire = _Wire();
    final container = _container(wire);
    await container
        .read(linkPreviewDisplayControllerProvider.notifier)
        .select(LinkPreviewDisplay.hide);
    for (final url in [_foreign, '$_home/invite/abc123']) {
      await _pump(tester, container, _list(url));
      expect(find.text(_show), findsNothing);
      expect(find.text('Ridgeline'), findsNothing);
    }
    expect(wire.urls, isEmpty);
  });

  testWidgets('a removal seen live takes the invite card with it', (
    tester,
  ) async {
    final wire = _Wire();
    await _pump(
      tester,
      _container(wire),
      _row(extras: const MessageExtras(linkPreviewsRemoved: true)),
    );
    expect(find.text(_show), findsNothing);
    expect(wire.urls, isEmpty);
  });

  testWidgets('removed link previews take the invite card with them', (
    tester,
  ) async {
    final wire = _Wire();
    await _pump(tester, _container(wire), _row(removed: true));
    expect(find.text(_show), findsNothing);
    expect(wire.urls, isEmpty);
  });
}
