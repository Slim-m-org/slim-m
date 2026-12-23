// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The audit log's filters, chips, folded runs and permission sentences, at phone and desktop widths.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/settings/providers/admin_audit_folding.dart';
import 'package:slimm_app/src/features/settings/providers/admin_audit_names.dart';
import 'package:slimm_app/src/features/settings/providers/admin_audit_wording.dart';
import 'package:slimm_app/src/features/settings/screens/admin/audit_log_screen.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'admin-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _names = AuditNames(
  channels: {'c-voice': 'voice'},
  users: {'u-bot': 'Jellyfin', 'u-pp': 'pp'},
  roles: {'r-all': 'everyone'},
);

/// Noon today, so rows a few minutes apart never fall on two days.
final int _noon = () {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day, 12).millisecondsSinceEpoch;
}();

Map<String, dynamic> _entry(
  int id, {
  String action = 'channel.delete',
  String? target,
  Map<String, dynamic> detail = const {},
  int minutesAgo = 0,
}) => {
  'id': id,
  'actor_id': 'u-pp',
  'action': action,
  'target_id': target ?? 'c$id',
  'detail': detail,
  'created_at': _noon - minutesAgo * 60000,
};

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

class _Rig {
  _Rig(this.seen);

  /// The audit-log requests, oldest first.
  final List<Uri> seen;
}

Future<_Rig> _pump(
  WidgetTester tester,
  FutureOr<http.Response> Function(Uri url) answer, {
  bool filters = true,
  Size size = const Size(900, 800),
  String? target,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final seen = <Uri>[];
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      adminAuditNamesProvider.overrideWith((ref) => _names),
      mockApiOverride((request) async {
        final path = request.url.path;
        if (path == '/space/audit-log') {
          seen.add(request.url);
          return answer(request.url);
        }
        if (path == '/version') {
          return _json({
            'name': 'slimm',
            'version': '1.0.0',
            'protocol': 1,
            'capabilities': [if (filters) 'audit_log_filters'],
          });
        }
        return _json(<Object>[]);
      }),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(body: AuditLogPane(targetId: target)),
      ),
    ),
  );
  await _until(tester, () => seen.isNotEmpty);
  return _Rig(seen);
}

/// Pumps fake time until [done], since the mock's answers only arrive as frames are pumped.
Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue);
}

/// Lets a sheet or menu that was just opened finish arriving.
Future<void> _opened(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

Finder _said(String text) => find.textContaining(text, findRichText: true);

Map<String, dynamic> _override(List<int> was, List<int> now) => {
  'overwrites': [
    {'kind': 'member', 'id': 'u-bot', 'was': was, 'now': now},
  ],
};

String _say(String action, Map<String, dynamic> detail) => describeAdminChange(
  AdminChange.fromJson(
    _entry(1, action: action, target: 'c-voice', detail: detail),
  ),
  _names,
);

void main() {
  group('wording', () {
    const both = Perm.viewChannel | Perm.connect;

    test('says who lost which rights, by the editor\'s labels', () {
      expect(
        _say('channel.overwrite_set', _override([0, 0], [0, both])),
        'denied Jellyfin View channels and Join voice channels in #voice',
      );
      expect(
        _say('channel.overwrite_clear', _override([0, both], [0, 0])),
        'removed the permission override of Jellyfin in #voice',
      );
      expect(
        _say(
          'channel.overwrites',
          _override([Perm.speak, 0], [Perm.sendMessages, 0]),
        ),
        'allowed Jellyfin Send messages and cleared Speak in voice channels '
        'in #voice',
      );
    });

    test('keeps the old wording for a row that recorded no change', () {
      expect(
        _say('channel.overwrite_set', const {}),
        'set a permission override on #voice',
      );
      expect(
        _say('channel.overwrites', const {}),
        'changed permissions on #voice',
      );
    });

    test('an unknown action reads as a neutral line', () {
      expect(
        _say('space.new_thing', const {}),
        'made a change (space new thing)',
      );
    });
  });

  group('folding', () {
    AdminChange install(int id, int minutesAgo, {String actor = 'u-pp'}) =>
        AdminChange.fromJson({
          ..._entry(
            id,
            action: 'module.install',
            target: 'm$id',
            minutesAgo: minutesAgo,
          ),
          'actor_id': actor,
        });

    test('a run is one person, one action, close together', () {
      final days = groupAuditLog([
        for (var i = 0; i < 9; i++) install(100 - i, i),
        install(50, 9, actor: 'u-other'),
        install(49, 60),
        install(48, 61),
      ]);
      expect(days.single.map((run) => run.length), [9, 1, 1, 1]);
      expect(
        describeAuditRun(days.single.first, _names),
        'installed 9 modules',
      );
    });

    testWidgets('a run is one line that opens', (tester) async {
      await _pump(
        tester,
        (_) => _json([
          for (var i = 0; i < 4; i++)
            _entry(
              9 - i,
              action: 'module.install',
              target: 'game-$i',
              minutesAgo: i,
            ),
        ]),
      );
      await _until(
        tester,
        () => _said('installed 4 modules').evaluate().isNotEmpty,
      );
      expect(_said('installed module game-0'), findsNothing);
      await tester.tap(_said('installed 4 modules'));
      await tester.pump();
      expect(_said('installed module game-0'), findsOneWidget);
    });
  });

  group('filters', () {
    testWidgets('an older server gets no filters and no filtered claim', (
      tester,
    ) async {
      final rig = await _pump(
        tester,
        (_) => _json([_entry(1)]),
        filters: false,
        target: 'c-voice',
      );
      await _until(tester, () => _said('deleted').evaluate().isNotEmpty);
      expect(find.byKey(const ValueKey('audit-search')), findsNothing);
      expect(find.byKey(const ValueKey('audit-chip-Where')), findsNothing);
      expect(rig.seen.first.queryParameters['target'], 'c-voice');
    });

    testWidgets('a link opens filtered, the chip removes it, Clear too', (
      tester,
    ) async {
      final rig = await _pump(
        tester,
        (url) => _json(
          url.queryParameters.containsKey('target') ? <Object>[] : [_entry(1)],
        ),
        target: 'c-voice',
      );
      await _until(
        tester,
        () => find.text('No changes match these filters').evaluate().isNotEmpty,
      );
      expect(find.byKey(const ValueKey('audit-chip-Where')), findsOneWidget);
      await tester.tap(find.text('Clear filters'));
      await _until(tester, () => _said('deleted').evaluate().isNotEmpty);
      expect(rig.seen.last.queryParameters.containsKey('target'), isFalse);
      expect(find.byKey(const ValueKey('audit-chip-Where')), findsNothing);
    });

    testWidgets('a late answer of an old search does not replace a newer one', (
      tester,
    ) async {
      final slow = Completer<http.Response>();
      final rig = await _pump(tester, (url) {
        return switch (url.queryParameters['q']) {
          'old' => slow.future,
          'new' => _json([
            _entry(2, detail: {'name': 'fresh'}),
          ]),
          _ => _json([_entry(1)]),
        };
      });
      final field = find.byKey(const ValueKey('audit-search'));
      await _until(tester, () => field.evaluate().isNotEmpty);
      await tester.enterText(field, 'old');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.enterText(field, 'new');
      await tester.pump(const Duration(milliseconds: 350));
      await _until(tester, () => _said('#fresh').evaluate().isNotEmpty);
      slow.complete(
        _json([
          _entry(3, detail: {'name': 'stale'}),
        ]),
      );
      await _until(tester, () => rig.seen.length == 3);
      await tester.pump();
      expect(_said('#fresh'), findsOneWidget);
      expect(_said('#stale'), findsNothing);
    });

    testWidgets('a group chosen from What is sent and shown as a chip', (
      tester,
    ) async {
      final rig = await _pump(tester, (_) => _json([_entry(1)]));
      await _until(
        tester,
        () => find
            .byKey(const ValueKey('audit-filter-What'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.tap(find.byKey(const ValueKey('audit-filter-What')));
      await _opened(tester);
      await tester.tap(find.text('Permissions'));
      await _until(
        tester,
        () => rig.seen.last.queryParameters['group'] == 'permissions',
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('audit-chip-What')), findsOneWidget);
    });

    testWidgets('a name in a row filters by it', (tester) async {
      final rig = await _pump(
        tester,
        (_) => _json([_entry(1, target: 'c-voice')]),
      );
      await _until(tester, () => _said('#voice').evaluate().isNotEmpty);
      await tester.tapOnText(find.textRange.ofSubstring('#voice'));
      await _until(
        tester,
        () => rig.seen.last.queryParameters['target'] == 'c-voice',
      );
    });
  });

  for (final size in const [Size(390, 800), Size(1280, 800)]) {
    testWidgets('the filters and chips fit at ${size.width} wide', (
      tester,
    ) async {
      await _pump(
        tester,
        (_) => _json([_entry(1, target: 'c-voice')]),
        size: size,
        target: 'c-voice',
      );
      final chip = find.byKey(const ValueKey('audit-chip-Where'));
      await _until(tester, () => chip.evaluate().isNotEmpty);
      expect(tester.takeException(), isNull);
      final search = tester.getRect(find.byKey(const ValueKey('audit-search')));
      final phone = size.width < 600;
      final control = tester.getRect(
        find.byKey(
          ValueKey(phone ? 'audit-filter-button' : 'audit-filter-Who'),
        ),
      );
      expect(search.overlaps(control), isFalse);
      expect(control.right, lessThanOrEqualTo(size.width));
      expect(tester.getRect(chip).top, greaterThanOrEqualTo(search.bottom));
      if (phone) {
        expect(control.height, greaterThanOrEqualTo(44));
        await tester.tap(find.byKey(const ValueKey('audit-filter-button')));
        await _opened(tester);
        await tester.tap(find.byKey(const ValueKey('audit-sheet-When')));
        await _opened(tester);
        expect(find.text('Last 7 days'), findsOneWidget);
      }
    });
  }
}
