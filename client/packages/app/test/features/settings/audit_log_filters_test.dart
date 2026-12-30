// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The audit log's filters, chips, folded runs and permission sentences, at phone and desktop widths.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/settings/providers/admin_audit_folding.dart';
import 'package:slimm_app/src/features/settings/providers/admin_audit_wording.dart';
import 'package:slimm_app/src/permissions.dart';

import 'audit_log_rig.dart';

Map<String, dynamic> _override(List<int> was, List<int> now) => {
  'overwrites': [
    {'kind': 'member', 'id': 'u-bot', 'was': was, 'now': now},
  ],
};

String _say(String action, Map<String, dynamic> detail) => describeAdminChange(
  AdminChange.fromJson(
    auditEntry(1, action: action, target: 'c-voice', detail: detail),
  ),
  auditTestNames,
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
          ...auditEntry(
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
        describeAuditRun(days.single.first, auditTestNames),
        'installed 9 modules',
      );
    });

    testWidgets('a run is one line that opens', (tester) async {
      await pumpAuditLog(
        tester,
        (_) => auditJson([
          for (var i = 0; i < 4; i++)
            auditEntry(
              9 - i,
              action: 'module.install',
              target: 'game-$i',
              minutesAgo: i,
            ),
        ]),
      );
      await auditUntil(
        tester,
        () => auditSaid('installed 4 modules').evaluate().isNotEmpty,
      );
      expect(auditSaid('installed module game-0'), findsNothing);
      await tester.tap(auditSaid('installed 4 modules'));
      await tester.pump();
      expect(auditSaid('installed module game-0'), findsOneWidget);
    });
  });

  group('filters', () {
    testWidgets('an older server gets no filters and no filtered claim', (
      tester,
    ) async {
      final rig = await pumpAuditLog(
        tester,
        (_) => auditJson([auditEntry(1)]),
        filters: false,
        target: 'c-voice',
      );
      await auditUntil(
        tester,
        () => auditSaid('deleted').evaluate().isNotEmpty,
      );
      expect(find.byKey(const ValueKey('audit-search')), findsNothing);
      expect(find.byKey(const ValueKey('audit-chip-Where')), findsNothing);
      expect(rig.seen.first.queryParameters['target'], 'c-voice');
    });

    testWidgets('a link opens filtered, the chip removes it, Clear too', (
      tester,
    ) async {
      final rig = await pumpAuditLog(
        tester,
        (url) => auditJson(
          url.queryParameters.containsKey('target')
              ? <Object>[]
              : [auditEntry(1)],
        ),
        target: 'c-voice',
      );
      await auditUntil(
        tester,
        () => find.text('No changes match these filters').evaluate().isNotEmpty,
      );
      expect(find.byKey(const ValueKey('audit-chip-Where')), findsOneWidget);
      await tester.tap(find.text('Clear filters'));
      await auditUntil(
        tester,
        () => auditSaid('deleted').evaluate().isNotEmpty,
      );
      expect(rig.seen.last.queryParameters.containsKey('target'), isFalse);
      expect(find.byKey(const ValueKey('audit-chip-Where')), findsNothing);
    });

    testWidgets('a late answer of an old search does not replace a newer one', (
      tester,
    ) async {
      final slow = Completer<http.Response>();
      final rig = await pumpAuditLog(tester, (url) {
        return switch (url.queryParameters['q']) {
          'old' => slow.future,
          'new' => auditJson([
            auditEntry(2, detail: {'name': 'fresh'}),
          ]),
          _ => auditJson([auditEntry(1)]),
        };
      });
      final field = find.byKey(const ValueKey('audit-search'));
      await auditUntil(tester, () => field.evaluate().isNotEmpty);
      await tester.enterText(field, 'old');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.enterText(field, 'new');
      await tester.pump(const Duration(milliseconds: 350));
      await auditUntil(tester, () => auditSaid('#fresh').evaluate().isNotEmpty);
      slow.complete(
        auditJson([
          auditEntry(3, detail: {'name': 'stale'}),
        ]),
      );
      await auditUntil(tester, () => rig.seen.length == 3);
      await tester.pump();
      expect(auditSaid('#fresh'), findsOneWidget);
      expect(auditSaid('#stale'), findsNothing);
      expect(
        rig.seen.last.queryParameters['text_actions'],
        'member.new_account_lift,discord_import.code,discord_import.token',
        reason: 'every sentence that says new holds it',
      );
    });

    testWidgets('a group chosen from What is sent and shown as a chip', (
      tester,
    ) async {
      final rig = await pumpAuditLog(tester, (_) => auditJson([auditEntry(1)]));
      await auditUntil(
        tester,
        () => find
            .byKey(const ValueKey('audit-filter-What'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.tap(find.byKey(const ValueKey('audit-filter-What')));
      await auditOpened(tester);
      await tester.tap(find.text('Permissions'));
      await auditUntil(
        tester,
        () => rig.seen.last.queryParameters['group'] == 'permissions',
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('audit-chip-What')), findsOneWidget);
    });

    testWidgets('a name in a row filters by it', (tester) async {
      final rig = await pumpAuditLog(
        tester,
        (_) => auditJson([auditEntry(1, target: 'c-voice')]),
      );
      await auditUntil(tester, () => auditSaid('#voice').evaluate().isNotEmpty);
      await tester.tapOnText(find.textRange.ofSubstring('#voice'));
      await auditUntil(
        tester,
        () => rig.seen.last.queryParameters['target'] == 'c-voice',
      );
    });
  });

  for (final size in const [Size(390, 800), Size(1280, 800)]) {
    testWidgets('the filters and chips fit at ${size.width} wide', (
      tester,
    ) async {
      await pumpAuditLog(
        tester,
        (_) => auditJson([auditEntry(1, target: 'c-voice')]),
        size: size,
        target: 'c-voice',
      );
      final chip = find.byKey(const ValueKey('audit-chip-Where'));
      await auditUntil(tester, () => chip.evaluate().isNotEmpty);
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
        await auditOpened(tester);
        await tester.tap(find.byKey(const ValueKey('audit-sheet-When')));
        await auditOpened(tester);
        expect(find.text('Last 7 days'), findsOneWidget);
      }
    });
  }
}
