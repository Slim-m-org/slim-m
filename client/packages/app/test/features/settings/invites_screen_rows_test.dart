// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Invites pane's rows and its create form: a row's failure stays on its
/// own invite when the list shifts, and a zero use limit never reaches the
/// server.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_entity_row.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import '../../support/invite_sheet.dart';
import '../../support/space_screens.dart';
import '../../ui_snapshot_support.dart' show loadRealFonts;

const _tokens = TokenPair(
  userId: 'user-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

String _inv(String code, {int uses = 0, int? maxUses, Duration? lasts}) =>
    jsonEncode({
      'code': code,
      'max_uses': maxUses,
      'uses': uses,
      'expires_at': lasts == null
          ? null
          : DateTime.now().add(lasts).millisecondsSinceEpoch,
      'created_at': 0,
      'revoked': false,
      'usable': true,
      'role_grant': null,
    });

const _json = {'content-type': 'application/json'};

Future<void> _pump(
  WidgetTester tester,
  Future<http.Response> Function(http.Request) handler,
) async {
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      myPermissionsProvider.overrideWithValue(Perm.createInvite),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      mockApiOverride(handler),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const InvitesTabScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

String _past(String code, {required bool revoked, int? expiresAt}) =>
    jsonEncode({
      'code': code,
      'max_uses': 1,
      'uses': revoked ? 0 : 1,
      'expires_at': expiresAt,
      'created_at': 0,
      'revoked': revoked,
      'usable': false,
      'role_grant': null,
    });

void main() {
  testWidgets('one use is said in the singular', (tester) async {
    await _pump(tester, (request) async {
      final list = [_past('code-used', revoked: false)];
      return http.Response('[${list.join(',')}]', 200, headers: _json);
    });

    await tester.tap(find.text('Past invites'));
    await pumpFrames(tester);
    expect(find.textContaining('1/1 use ·'), findsOneWidget);
  });

  setUpAll(loadRealFonts);

  testWidgets('used and revoked invites are folded away and counted', (
    tester,
  ) async {
    await _pump(tester, (request) async {
      final list = [
        _inv('code-live'),
        _past('code-used', revoked: false),
        _past('code-gone', revoked: true),
      ];
      return http.Response('[${list.join(',')}]', 200, headers: _json);
    });

    expect(find.text('code-live'), findsOneWidget);
    expect(find.text('code-used'), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp('^Past invites, 2, collapsed')),
      findsOneWidget,
    );
    await tester.tap(find.text('Past invites'));
    await pumpFrames(tester);
    expect(find.text('code-used'), findsOneWidget);
    expect(find.text('code-gone'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('^Revoke invite')),
      findsOneWidget,
      reason: 'only the invite still in force can be revoked',
    );
  });

  testWidgets('every button of a row says which invite it is for', (
    tester,
  ) async {
    await _pump(tester, (request) async {
      return http.Response(
        '[${_inv('code-a')},${_inv('code-b')}]',
        200,
        headers: _json,
      );
    });
    for (final code in ['code-a', 'code-b']) {
      for (final does in ['Copy link of', 'Copy code of', 'Revoke']) {
        expect(find.bySemanticsLabel('$does invite $code'), findsOneWidget);
      }
    }
  });

  testWidgets('a past code is read in full on the smallest phone', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final (width, code) in [
      (320.0, 'AB12CD34EF'),
      (320.0, 'summer-festival-2026'),
      (900.0, 'AB12CD34EF'),
    ]) {
      tester.view.physicalSize = Size(width, 1600);
      await _pump(tester, (request) async {
        return http.Response(
          '[${_past(code, revoked: false)}]',
          200,
          headers: _json,
        );
      });
      await tester.tap(find.text('Past invites'));
      await pumpFrames(tester);
      final shown = tester.renderObject<RenderParagraph>(find.text(code));
      expect(shown.overflow, TextOverflow.clip, reason: code);
      expect(shown.didExceedMaxLines, isFalse, reason: code);
      final badge = tester.getRect(find.text('FULLY USED'));
      final text = tester.getRect(find.text(code));
      if (width < 600) {
        expect(badge.top, greaterThanOrEqualTo(text.bottom), reason: code);
      } else {
        expect(badge.left, greaterThan(text.right), reason: code);
        expect(badge.center.dy, moreOrLessEquals(text.center.dy, epsilon: 1));
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets(
    'a revoke error stays on its own invite when a new one is added',
    (tester) async {
      var created = false;
      await _pump(tester, (request) async {
        if (request.method == 'GET' && request.url.path == '/invites') {
          final list = created
              ? [_inv('code-c'), _inv('code-a'), _inv('code-b')]
              : [_inv('code-a'), _inv('code-b')];
          return http.Response('[${list.join(',')}]', 200, headers: _json);
        }
        if (request.method == 'DELETE') {
          return http.Response(
            jsonEncode({'error': 'boom'}),
            500,
            headers: _json,
          );
        }
        if (request.method == 'POST') {
          created = true;
          return http.Response(_inv('code-c'), 200, headers: _json);
        }
        return http.Response('{}', 404, headers: _json);
      });

      await tester.tap(
        find.descendant(
          of: find.widgetWithText(SettingsEntityRow, 'code-b'),
          matching: find.byIcon(AppIcons.revoke),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Revoke'));
      await tester.pumpAndSettle();
      Finder errorIn(String code) => find.descendant(
        of: find.widgetWithText(SettingsEntityRow, code),
        matching: find.byType(AppErrorState),
      );
      expect(errorIn('code-b'), findsOneWidget, reason: 'precondition');

      await openInviteSheet(tester);
      await submitInvite(tester);
      expect(find.text('code-c'), findsWidgets);

      expect(
        errorIn('code-a'),
        findsNothing,
        reason: 'code-a never failed, but the unkeyed row State moved to it',
      );
      expect(errorIn('code-b'), findsOneWidget);
    },
  );

  testWidgets('a new link stands on top until it is done with or revoked', (
    tester,
  ) async {
    final codes = <String>[];
    await _pump(tester, (request) async {
      if (request.method == 'GET' && request.url.path == '/invites') {
        return http.Response('[${codes.map(_inv).join(',')}]', 200);
      }
      if (request.method == 'POST') {
        codes.insert(0, 'fresh-${codes.length}');
        return http.Response(_inv(codes.first), 200, headers: _json);
      }
      codes.remove(request.url.pathSegments.last);
      return http.Response('', 204);
    });

    await openInviteSheet(tester);
    await submitInvite(tester);
    final link = find.textContaining('/invite/fresh-0');
    expect(
      tester.getRect(link).bottom,
      lessThan(tester.getRect(find.text('fresh-0')).top),
    );
    await tester.tap(find.text('Done'));
    await pumpFrames(tester);
    expect(link, findsNothing);
    expect(find.text('fresh-0'), findsOneWidget, reason: 'still in the list');

    await openInviteSheet(tester);
    await submitInvite(tester);
    expect(find.textContaining('/invite/fresh-1'), findsOneWidget);
    await tester.tap(find.byIcon(AppIcons.revoke).first);
    await pumpFrames(tester, frames: 30);
    await tester.tap(find.text('Revoke'));
    await pumpFrames(tester, frames: 30);
    expect(find.textContaining('fresh-1'), findsNothing);
  });

  testWidgets('a row says what is left of its uses and its time', (
    tester,
  ) async {
    final invites = [
      _inv('a', uses: 1, lasts: const Duration(days: 7)),
      _inv('b', maxUses: 5, lasts: const Duration(hours: 25)),
      _inv('c', lasts: const Duration(hours: 5)),
      _inv('d', lasts: const Duration(seconds: 90)),
      _past(
        'gone',
        revoked: true,
        expiresAt: DateTime(2199, 1, 2).millisecondsSinceEpoch,
      ),
    ];
    await _pump(
      tester,
      (request) async =>
          http.Response('[${invites.join(',')}]', 200, headers: _json),
    );
    expect(find.text('1 use · 7 days left'), findsOneWidget);
    expect(find.text('0/5 uses · 1 day left'), findsOneWidget);
    expect(find.text('0 uses · 5 hours left'), findsOneWidget);
    expect(find.text('0 uses · 2 minutes left'), findsOneWidget);
    expect(
      find.byTooltip(RegExp(r'^Ends .+\d')),
      findsNWidgets(4),
      reason: 'the exact moment is still there to look up',
    );
    await tester.tap(find.text('0/5 uses · 1 day left'));
    await pumpFrames(tester);
    expect(find.textContaining(RegExp(r'^Ends .+\d')), findsOneWidget);
    await tester.tap(find.text('Past invites'));
    await pumpFrames(tester);
    expect(find.text('0/1 use · Expires 2199-01-02'), findsOneWidget);
  });

  testWidgets('older invites can be asked for with the past ones folded', (
    tester,
  ) async {
    final asked = <String?>[];
    await _pump(tester, (request) async {
      final before = request.url.queryParameters['before'];
      asked.add(before);
      final page = before == null
          ? [
              for (var i = 0; i < invitePageSize; i++)
                _past('code-$i', revoked: false),
            ]
          : [_past('code-old', revoked: true)];
      return http.Response('[${page.join(',')}]', 200, headers: _json);
    });
    expect(find.text('No active invites'), findsOneWidget);
    expect(
      find.bySemanticsLabel(
        RegExp('^Past invites, $invitePageSize\\+, collapsed'),
      ),
      findsOneWidget,
    );
    // Below both cards: it brings active invites as well as past ones.
    final past = find.bySemanticsLabel(RegExp('^Past invites, '));
    expect(
      tester.getRect(find.text('Load more')).top,
      greaterThan(tester.getRect(past).bottom + AppSpacing.s8),
    );
    await tester.tap(find.text('Load more'));
    await pumpFrames(tester);
    expect(asked, [null, 'code-${invitePageSize - 1}']);
    expect(find.text('Load more'), findsNothing);
    expect(
      find.bySemanticsLabel(
        RegExp('^Past invites, ${invitePageSize + 1}, collapsed'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('a use limit of zero is refused inline and never sent', (
    tester,
  ) async {
    final posts = <String>[];
    await _pump(tester, (request) async {
      if (request.method == 'POST') posts.add(request.body);
      return http.Response('[]', 200, headers: _json);
    });

    await openInviteSheet(tester);
    await tester.enterText(find.byType(TextField).first, '0');
    await tester.pump();
    await submitInvite(tester);

    expect(posts, isEmpty);
    expect(find.textContaining('leave blank for unlimited'), findsOneWidget);
  });
}
