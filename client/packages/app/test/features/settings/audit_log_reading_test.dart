// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the audit log's lines say: folded runs, long rows and names, and the
/// filter controls under large text and a keyboard.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/settings/providers/admin_audit_folding.dart';
import 'package:slimm_app/src/features/settings/providers/admin_audit_wording.dart';
import 'package:slimm_app/src/features/settings/screens/admin/audit_log_screen.dart';

import 'audit_log_rig.dart';

AdminChange _change(
  int id,
  String action,
  String? target, [
  Map<String, dynamic> detail = const {},
]) => AdminChange.fromJson({
  ...auditEntry(id, action: action, detail: detail),
  'target_id': target,
});

Map<String, dynamic> _member(String id, List<int> now) => {
  'overwrites': [
    {
      'kind': 'member',
      'id': id,
      'was': [0, 0],
      'now': now,
    },
  ],
};

Map<String, dynamic> _person(String id, String username, String name) => {
  'id': id,
  'username': username,
  'display_name': name,
  'created_at': 0,
};

String _fold(List<AdminChange> run) => describeAuditRun(run, auditTestNames);

void main() {
  group('a folded line', () {
    test('repeats a sentence only when every row says it', () {
      expect(
        _fold([
          _change(
            3,
            'channel.overwrite_set',
            'c-voice',
            _member('u-bot', [0, 2]),
          ),
          _change(
            2,
            'channel.overwrite_set',
            'c-voice',
            _member('u-pp', [2, 0]),
          ),
          _change(
            1,
            'channel.overwrite_set',
            'c-voice',
            _member('u-pp', [0, 2]),
          ),
        ]),
        'changed permissions in #voice 3 times',
      );
      expect(
        _fold([
          _change(3, 'channel.update', 'c-voice', {
            'fields': ['topic'],
          }),
          _change(2, 'channel.update', 'c-voice', {
            'fields': ['name'],
          }),
          _change(1, 'channel.update', 'c-voice', {
            'fields': ['topic'],
          }),
        ]),
        'made 3 changes to #voice',
      );
      expect(
        _fold([
          for (var i = 1; i <= 3; i++) _change(i, 'module.enable', 'dice'),
        ]),
        'turned on module dice, 3 times',
      );
    });

    test('counts things by their distinct target', () {
      expect(
        _fold([
          _change(3, 'module.install', 'dice'),
          _change(2, 'module.install', 'dice'),
          _change(1, 'module.install', 'polls'),
        ]),
        'installed 2 modules',
      );
    });
  });

  test('a row about many overrides names a few and counts the rest', () {
    final said = describeAdminChange(
      _change(1, 'channel.overwrites', 'c-voice', {
        'overwrites': [
          for (var i = 0; i < 36; i++)
            {
              'kind': 'member',
              'id': 'u-pp',
              'was': [0, 0],
              'now': [2, 0],
            },
        ],
        'overwrites_omitted': 164,
      }),
      auditTestNames,
    );
    expect('allowed pp'.allMatches(said), hasLength(4));
    expect(said, endsWith('and 196 more in #voice'));
  });

  test('a row whose overrides are withheld says only that they changed', () {
    for (final action in ['channel.overwrite_set', 'channel.overwrites_sync']) {
      expect(
        describeAdminChange(
          _change(1, action, 'c-voice', {'overwrites_withheld': true}),
          auditTestNames,
        ),
        'changed permissions in #voice',
      );
    }
  });

  test('a role is named from the row when the client holds no roles', () {
    final change = AdminChange.fromJson({
      ...auditEntry(1, action: 'role.update', target: 'r-mods'),
      'role_names': {'r-mods': 'Mods'},
    });
    const none = AuditNames();
    expect(
      describeAdminChange(change, none.withLogged([change])),
      'changed role Mods',
    );
  });

  testWidgets('an old row names the member it was about', (tester) async {
    await pumpAuditLog(
      tester,
      (_) => auditJson([
        auditEntry(
          1,
          action: 'channel.overwrite_set',
          detail: {
            'params': {'kind': 'member', 'id': 'u-kit'},
          },
        ),
      ]),
      names: null,
      users: [_person('u-pp', 'pp', 'pp'), _person('u-kit', 'kit', 'Kit')],
    );
    await auditUntil(
      tester,
      () => auditSaid('override for Kit').evaluate().isNotEmpty,
    );
  });

  testWidgets('two people who share a name show their usernames', (
    tester,
  ) async {
    await pumpAuditLog(
      tester,
      (_) => auditJson([auditEntry(1, action: 'role.assign', target: 'u-2')]),
      names: null,
      users: [_person('u-pp', 'sam', 'Sam'), _person('u-2', 'sam2', 'Sam')],
    );
    await auditUntil(
      tester,
      () => auditSaid(
        'Sam (sam) gave a role to Sam (sam2)',
      ).evaluate().isNotEmpty,
    );
  });

  testWidgets('text still being typed survives choosing a filter', (
    tester,
  ) async {
    final rig = await pumpAuditLog(tester, (_) => auditJson([auditEntry(1)]));
    final field = find.byKey(const ValueKey('audit-search'));
    await auditUntil(tester, () => field.evaluate().isNotEmpty);
    await tester.enterText(field, 'kit');
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byKey(const ValueKey('audit-filter-What')));
    await auditOpened(tester);
    await tester.tap(find.text('Permissions'));
    await auditUntil(
      tester,
      () => rig.seen.last.queryParameters['group'] == 'permissions',
    );
    expect(rig.seen.last.queryParameters['q'], 'kit');
    expect(find.byKey(const ValueKey('audit-chip-Search')), findsOneWidget);
  });

  testWidgets('a search refused while others run is asked again', (
    tester,
  ) async {
    var asked = 0;
    await pumpAuditLog(
      tester,
      (_) => asked++ == 0
          ? http.Response('{"error":"slow down"}', 429)
          : auditJson([auditEntry(1)]),
    );
    await tester.pump(const Duration(seconds: 2));
    await auditUntil(tester, () => auditSaid('deleted').evaluate().isNotEmpty);
    expect(asked, 2);
  });

  testWidgets('a refused search is dropped once a newer one is typed', (
    tester,
  ) async {
    final rig = await pumpAuditLog(
      tester,
      (url) => url.queryParameters['q'] == 'old'
          ? http.Response('{"error":"slow down"}', 429)
          : auditJson([auditEntry(1)]),
    );
    final field = find.byKey(const ValueKey('audit-search'));
    await auditUntil(tester, () => field.evaluate().isNotEmpty);
    await tester.enterText(field, 'old');
    await tester.pump(const Duration(milliseconds: 310));
    await tester.enterText(field, 'new');
    await tester.pump(const Duration(milliseconds: 310));
    await tester.pump(const Duration(seconds: 10));
    expect(
      rig.seen.where((u) => u.queryParameters['q'] == 'old'),
      hasLength(1),
    );
  });

  testWidgets('a row with links still reads as its whole sentence', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpAuditLog(
      tester,
      (_) => auditJson([auditEntry(1, target: 'c-voice')]),
    );
    await auditUntil(tester, () => auditSaid('deleted').evaluate().isNotEmpty);
    await auditOpened(tester);
    expect(
      tester.getSemantics(find.byKey(const ValueKey(1))).label,
      contains('deleted #voice'),
    );
    semantics.dispose();
  });

  for (final width in const [620.0, 700.0]) {
    testWidgets('large text gives the search its own row at $width', (
      tester,
    ) async {
      await pumpAuditLog(
        tester,
        (_) => auditJson([auditEntry(1)]),
        size: Size(width, 800),
        textScale: 2,
      );
      final who = find.byKey(const ValueKey('audit-filter-Who'));
      await auditUntil(tester, () => who.evaluate().isNotEmpty);
      expect(tester.takeException(), isNull);
      final search = tester.getRect(find.byKey(const ValueKey('audit-search')));
      expect(tester.getRect(who).top, greaterThanOrEqualTo(search.bottom));
    });
  }

  testWidgets('the phone sheet scrolls above the keyboard at large text', (
    tester,
  ) async {
    await pumpAuditLog(
      tester,
      (_) => auditJson([
        for (var i = 0; i < 30; i++)
          auditEntry(i + 1, action: 'module.enable', target: 'mod-$i'),
      ]),
      size: const Size(390, 800),
      textScale: 2,
    );
    final button = find.byKey(const ValueKey('audit-filter-button'));
    await auditUntil(tester, () => button.evaluate().isNotEmpty);
    await tester.tap(button);
    await auditOpened(tester);
    await tester.tap(find.byKey(const ValueKey('audit-sheet-Where')));
    await auditOpened(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 336);
    await auditOpened(tester);
    expect(tester.takeException(), isNull);
    final search = find.byKey(const ValueKey('choice-search'));
    await tester.ensureVisible(search);
    await auditOpened(tester);
    expect(tester.getRect(search).bottom, lessThanOrEqualTo(800 - 336));
  });

  testWidgets('back says channel settings when that is where it leads', (
    tester,
  ) async {
    await pumpAuditLog(tester, (_) => auditJson([auditEntry(1)]));
    await auditUntil(
      tester,
      () => find.byKey(const ValueKey('audit-search')).evaluate().isNotEmpty,
    );
    final context = tester.element(find.byKey(const ValueKey('audit-search')));
    Navigator.of(context)
        .push<void>(
          MaterialPageRoute(
            builder: (_) => const AuditLogScreen(targetId: 'c1'),
          ),
        )
        .ignore();
    await auditOpened(tester);
    expect(find.byTooltip('Back to channel settings'), findsOneWidget);
  });
}
