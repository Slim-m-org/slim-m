// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tests for the invites screen: creating one posts the chosen options, and
/// revoking one is gated behind a confirmation that actually says what
/// happens, matching `confirm_dialog.dart`'s contract.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/settings/screens/admin/invites_screen.dart';
import 'package:slimm_app/src/widgets/toast_overlay.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import '../../support/invite_sheet.dart';
import '../../support/space_screens.dart';
import '../../support/toast_host.dart';

const _tokens = TokenPair(
  userId: 'user-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

String _inviteJson(
  String code, {
  bool revoked = false,
  int? maxUses,
  int uses = 0,
  int? expiresAt,
  bool usable = true,
  String? roleGrant,
}) => jsonEncode({
  'code': code,
  'max_uses': maxUses,
  'uses': uses,
  'expires_at': expiresAt,
  'created_at': 0,
  'revoked': revoked,
  'usable': usable,
  'role_grant': roleGrant,
});

Future<ProviderContainer> _pump(
  WidgetTester tester,
  http.Response Function(http.Request) handler,
) async {
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      // CREATE_INVITE only: MANAGE_SERVER would add a row this mock cannot serve.
      myPermissionsProvider.overrideWithValue(Perm.createInvite),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      mockApiOverride((request) async => handler(request)),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const InvitesTabScreen(),
        builder: (context, child) => Stack(
          children: [
            child ?? const SizedBox.shrink(),
            const Positioned.fill(child: ToastOverlay()),
          ],
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  testWidgets(
    'revoking an invite is blocked until the confirmation is accepted',
    (tester) async {
      final deletes = <Uri>[];
      var listed = false;
      await _pump(tester, (request) {
        if (request.method == 'GET' && request.url.path == '/invites') {
          listed = true;
          return http.Response(
            '[${_inviteJson('welcome-123')}]',
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'DELETE') {
          deletes.add(request.url);
          return http.Response('', 204);
        }
        return http.Response(
          '{}',
          404,
          headers: {'content-type': 'application/json'},
        );
      });
      expect(listed, isTrue);
      expect(find.text('welcome-123'), findsOneWidget);

      // Cancelling leaves the invite alone: no DELETE is ever sent.
      await tester.tap(find.byIcon(AppIcons.revoke));
      await tester.pumpAndSettle();
      expect(find.text('Cancel'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(deletes, isEmpty);
      expect(find.text('welcome-123'), findsOneWidget);

      // Confirming sends exactly one DELETE for the code shown.
      await tester.tap(find.byIcon(AppIcons.revoke));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Revoke'));
      await tester.pumpAndSettle();
      expect(deletes, hasLength(1));
      expect(deletes.single.path, '/invites/welcome-123');
    },
  );

  testWidgets('creating an invite posts the chosen uses and shows the code', (
    tester,
  ) async {
    final posts = <(Uri, Map<String, dynamic>)>[];
    await _pump(tester, (request) {
      if (request.method == 'GET' && request.url.path == '/invites') {
        return http.Response(
          '[]',
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.method == 'POST' && request.url.path == '/invites') {
        posts.add((
          request.url,
          jsonDecode(request.body) as Map<String, dynamic>,
        ));
        return http.Response(
          _inviteJson('fresh-code'),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response(
        '{}',
        404,
        headers: {'content-type': 'application/json'},
      );
    });

    await openInviteSheet(tester);
    await tester.enterText(find.byType(TextField).first, '5');
    await submitInvite(tester);

    expect(posts, hasLength(1));
    expect(posts.single.$2, {'max_uses': 5});
    expect(find.text('Uses allowed'), findsNothing, reason: 'the sheet closed');
    expect(find.text('Your new invite'), findsOneWidget);
    expect(find.textContaining('/invite/fresh-code'), findsOneWidget);
  });

  testWidgets('an empty "Uses allowed" still creates an unlimited invite', (
    tester,
  ) async {
    final posts = <Map<String, dynamic>>[];
    await _pump(tester, (request) {
      if (request.method == 'GET' && request.url.path == '/invites') {
        return http.Response(
          '[]',
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.method == 'POST' && request.url.path == '/invites') {
        posts.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response(
          _inviteJson('fresh-code'),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response(
        '{}',
        404,
        headers: {'content-type': 'application/json'},
      );
    });

    // Blank is the deliberate way to ask for unlimited; it must still work.
    await openInviteSheet(tester);
    await submitInvite(tester);

    expect(posts, hasLength(1));
    expect(posts.single, isEmpty, reason: 'no max_uses key means unlimited');
    expect(find.text('Uses allowed'), findsNothing, reason: 'the sheet closed');
    expect(find.text('Your new invite'), findsOneWidget);
    expect(find.textContaining('/invite/fresh-code'), findsOneWidget);
  });

  testWidgets(
    'a typo in "Uses allowed" is refused rather than becoming unlimited',
    (tester) async {
      var posted = false;
      await _pump(tester, (request) {
        if (request.method == 'GET' && request.url.path == '/invites') {
          return http.Response(
            '[]',
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'POST' && request.url.path == '/invites') {
          posted = true;
          return http.Response(
            _inviteJson('fresh-code'),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          '{}',
          404,
          headers: {'content-type': 'application/json'},
        );
      });

      // Digits alone reach the field; an int too long to parse is what remains.
      await openInviteSheet(tester);
      await tester.enterText(find.byType(TextField).first, '9' * 25);
      await tester.pump();
      expect(
        find.text('Enter a number above 0, or leave blank for unlimited.'),
        findsOneWidget,
      );

      await submitInvite(tester);

      expect(posted, isFalse);
      expect(find.textContaining('fresh-code'), findsNothing);
    },
  );

  testWidgets(
    'a create that fails outside ApiException still clears the busy flag',
    (tester) async {
      await _pump(tester, (request) {
        if (request.method == 'GET' && request.url.path == '/invites') {
          return http.Response(
            '[]',
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'POST' && request.url.path == '/invites') {
          // A body missing required fields makes fromJson throw a bare TypeError.
          return http.Response(
            '{}',
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          '{}',
          404,
          headers: {'content-type': 'application/json'},
        );
      });

      await openInviteSheet(tester);
      // This type deliberately escapes uncaught; a zone catches it here instead.
      Object? escaped;
      await runZonedGuarded(() async {
        await tester.tap(inviteSheetSubmit());
        await tester.pump();
        await tester.pump();
      }, (error, stack) => escaped = error);

      expect(escaped, isA<TypeError>());
      expect(find.text('Creating...'), findsNothing);
      expect(tester.widget<AppButton>(inviteSheetSubmit()).disabled, isFalse);
    },
  );

  /// The create form used to render `e.message` in a `SnackBar`, so a
  /// dropped connection surfaced its own Dart exception string.
  testWidgets(
    'a create that cannot reach the server shows a safe sentence inline',
    (tester) async {
      await _pump(tester, (request) {
        if (request.method == 'GET' && request.url.path == '/invites') {
          return http.Response(
            '[]',
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'POST' && request.url.path == '/invites') {
          throw const SocketException('connection refused');
        }
        return http.Response(
          '{}',
          404,
          headers: {'content-type': 'application/json'},
        );
      });

      await openInviteSheet(tester);
      await submitInvite(tester);

      expect(errorToasts(tester), isEmpty);
      expect(find.byType(AppErrorState), findsOneWidget);
      expect(find.textContaining('SocketException'), findsNothing);
      expect(
        find.textContaining('the server could not be reached'),
        findsOneWidget,
      );
    },
  );

  testWidgets('a fully used invite reads as such, not as expired', (
    tester,
  ) async {
    await _pump(tester, (request) {
      if (request.method == 'GET' && request.url.path == '/invites') {
        return http.Response(
          '[${_inviteJson('AB12CD34EF', maxUses: 10, uses: 10, usable: false)}]',
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response(
        '{}',
        404,
        headers: {'content-type': 'application/json'},
      );
    });

    await tester.tap(find.text('Past invites'));
    await pumpFrames(tester);
    expect(find.text('10/10 uses · Never expires'), findsOneWidget);
    expect(
      find.text('FULLY USED'),
      findsOneWidget,
      reason:
          'a spent code needs its own label; "10/10 uses" sitting under '
          '"EXPIRED" tells an admin the wrong thing is wrong',
    );
    expect(find.text('EXPIRED'), findsNothing);
  });

  testWidgets('a genuinely expired invite is labelled that way', (
    tester,
  ) async {
    final expiresAt = DateTime(1970, 1, 5, 12).millisecondsSinceEpoch;
    await _pump(tester, (request) {
      if (request.method == 'GET' && request.url.path == '/invites') {
        return http.Response(
          '[${_inviteJson('GH56IJ78KL', expiresAt: expiresAt, usable: false)}]',
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response(
        '{}',
        404,
        headers: {'content-type': 'application/json'},
      );
    });

    await tester.tap(find.text('Past invites'));
    await pumpFrames(tester);
    expect(find.text('EXPIRED'), findsOneWidget);
    expect(find.text('0 uses · Expired 1970-01-05'), findsOneWidget);
    expect(find.text('FULLY USED'), findsNothing);
  });

  testWidgets('the role an invite grants is named, not hidden', (tester) async {
    await _pump(tester, (request) {
      if (request.method == 'GET' && request.url.path == '/invites') {
        return http.Response(
          '[${_inviteJson('MN90OP12QR', roleGrant: 'role-1')}]',
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.method == 'GET' && request.url.path == '/roles') {
        return http.Response(
          jsonEncode([
            {
              'id': 'role-1',
              'name': 'Moderators',
              'permissions': 0,
              'is_everyone': false,
              'created_at': 0,
            },
          ]),
          200,
        );
      }
      return http.Response(
        '{}',
        404,
        headers: {'content-type': 'application/json'},
      );
    });

    expect(find.textContaining('Moderators'), findsOneWidget);
  });

  testWidgets('an existing code can be copied without revoking it', (
    tester,
  ) async {
    await _pump(tester, (request) {
      if (request.method == 'GET' && request.url.path == '/invites') {
        return http.Response(
          '[${_inviteJson('welcome-123')}]',
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response(
        '{}',
        404,
        headers: {'content-type': 'application/json'},
      );
    });

    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.tap(find.byIcon(AppIcons.copy));
    await tester.pump();

    expect(find.text('Invite code copied.'), findsOneWidget);
    // Drains the toast's own dismiss timer so it is not still pending once this test tears down.
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a member the Space lets invite sees their own, no button', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        myPermissionsProvider.overrideWithValue(0),
        sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
        mockApiOverride((request) async {
          final json = switch (request.url.path) {
            '/version' =>
              '{"name":"slim-m","version":"1.0.0","protocol":1,"members_can_invite":true}',
            '/invites' => '[${_inviteJson('mine-123')}]',
            _ => '{}',
          };
          return http.Response(
            json,
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const InvitesScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('mine-123'), findsWidgets);
    expect(inviteCreateButton(), findsNothing);
  });

  testWidgets('a full page offers Load more and appends the next page after '
      'the last code', (tester) async {
    final befores = <String?>[];
    await _pump(tester, (request) {
      if (request.method == 'GET' && request.url.path == '/invites') {
        final before = request.url.queryParameters['before'];
        befores.add(before);
        final codes = before == null
            ? [for (var i = 0; i < invitePageSize; i++) 'code-$i']
            : ['last-page'];
        return http.Response(
          '[${codes.map(_inviteJson).join(',')}]',
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('{}', 404);
    });
    expect(befores, [null]);
    expect(find.text('last-page'), findsNothing);

    final more = find.text('Load more');
    await tester.ensureVisible(more);
    await tester.pumpAndSettle();
    await tester.tap(more);
    await tester.pumpAndSettle();

    expect(befores, [null, 'code-${invitePageSize - 1}']);
    expect(find.text('Load more'), findsNothing);
    expect(find.text('last-page', skipOffstage: false), findsOneWidget);
  });
}
