// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The numbers beside the entries of Space settings, and who gets them.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/admin_alerts/providers/admin_alerts.dart';
import 'package:slimm_app/src/features/join_wait/providers/join_requests.dart';
import 'package:slimm_app/src/features/members/providers/reports_controller.dart';
import 'package:slimm_app/src/features/move_server/providers/claim_requests.dart';
import 'package:slimm_app/src/features/settings/providers/dock_outdated.dart';
import 'package:slimm_app/src/features/settings/providers/space_page_counts.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';

class _Reports extends ReportsController {
  _Reports(this.count, {this.more = false});

  final int count;
  final bool more;

  @override
  ReportsState build() => ReportsState(
    items: [
      for (var i = 0; i < count; i++)
        api.Report(
          id: '$i',
          reporterId: null,
          subjectKind: api.ReportSubject.user,
          subjectId: 'user-1',
          channelId: null,
          reason: 'spam',
          snapshot: null,
          subjectAuthorId: null,
          createdAt: i,
        ),
    ],
    more: more,
    query: null,
  );
}

class _Claims extends WaitingClaimRequests {
  _Claims(this.waiting, this.next);

  final List<int> waiting;
  final String? next;

  @override
  Future<api.ClaimRequestPart<api.ClaimedPerson>> build() async =>
      api.ClaimRequestPart([
        for (final (i, count) in waiting.indexed)
          api.ClaimedPerson(
            id: '$i',
            name: 'Person $i',
            username: 'person$i@discord',
            messages: 1,
            waiting: count,
            requests: const api.ClaimRequestPart([], null),
          ),
      ], next);
}

api.AdminAlert _alert(String kind, {int? resolvedAt}) => api.AdminAlert(
  kind: kind,
  subject: '',
  detail: '',
  raisedAt: 1,
  resolvedAt: resolvedAt,
);

/// What [count] says once everything it waits for has answered.
Future<String?> _read(
  ProviderListenable<String?> count,
  int permissions,
  List<Override> overrides,
) async {
  final container = ProviderContainer(
    overrides: [
      myPermissionsProvider.overrideWithValue(permissions),
      ...overrides,
    ],
  );
  addTearDown(container.dispose);
  final held = container.listen(count, (_, _) {});
  await pumpEventQueue();
  return held.read();
}

void main() {
  group('reports', () {
    Future<String?> count(int reports, {bool more = false, int? permissions}) =>
        _read(openReportsCountProvider, permissions ?? Perm.manageMessages, [
          reportsControllerProvider.overrideWith(
            () => _Reports(reports, more: more),
          ),
        ]);

    test('nothing open has no number', () async {
      expect(await count(0), isNull);
    });

    test('the open ones are counted', () async {
      expect(await count(3), '3');
    });

    test('a full page says there may be more', () async {
      expect(await count(50, more: true), '50+');
    });

    test('whoever sees only the history has none', () async {
      expect(await count(3, permissions: Perm.viewModerationHistory), isNull);
    });
  });

  group('joining', () {
    Future<String?> count(
      int permissions, {
      int people = 0,
      List<int> claims = const [],
      String? next,
    }) => _read(joiningCountProvider, permissions, [
      joinRequestCountProvider.overrideWithValue(people),
      waitingClaimRequestsProvider.overrideWith(() => _Claims(claims, next)),
    ]);

    test('nobody waiting has no number', () async {
      expect(await count(Perm.administrator), isNull);
    });

    test('an administrator also answers for old messages', () async {
      expect(await count(Perm.administrator, people: 2, claims: [1, 2]), '5');
      expect(await count(Perm.administrator, claims: [1], next: 'b'), '1+');
    });

    test('whoever lets people in counts only people', () async {
      expect(await count(Perm.kickMembers, people: 2, claims: [1, 2]), '2');
    });
  });

  group('server health', () {
    Future<String?> count(List<api.AdminAlert> alerts, {bool muted = false}) =>
        _read(openAlertsCountProvider, Perm.manageServer, [
          adminAlertsProvider.overrideWith(
            (ref) async => api.AdminAlerts(alerts: alerts, muted: muted),
          ),
        ]);

    test('open alerts count, recovered ones and claims do not', () async {
      expect(
        await count([
          _alert('disk_low'),
          _alert('backup', resolvedAt: 2),
          _alert(claimRequestsAlert),
        ]),
        '1',
      );
      expect(await count([_alert(claimRequestsAlert)]), isNull);
    });

    test('muted alerts have no number', () async {
      expect(await count([_alert('disk_low')], muted: true), isNull);
    });
  });

  test('module updates count once the list was opened', () async {
    var asked = 0;
    final container = ProviderContainer(
      overrides: [
        dockCatalogProvider.overrideWith((ref) async {
          asked++;
          return DockCatalog(
            entries: const [
              api.DockIndexEntry(
                id: 'dice',
                name: 'Dice',
                version: '2.0.0',
                summary: '',
              ),
            ],
            installed: [
              api.InstalledDockModule.fromJson({
                'id': 'dice',
                'name': 'Dice',
                'version': '1.0.0',
                'artifact_sha256': 'a' * 64,
                'approved_capabilities': <String>[],
                'approved_host_capabilities': <String>[],
                'extension_points': <Map<String, dynamic>>[],
                'enabled': true,
                'installed_at': 1000,
              }),
            ],
          );
        }),
      ],
    );
    addTearDown(container.dispose);
    final seen = container.listen(modulesSeenProvider, (_, _) {});
    final count = container.listen(moduleUpdatesCountProvider, (_, _) {});
    await pumpEventQueue();
    expect(count.read(), isNull);
    expect(asked, 0);

    container.read(modulesSeenProvider.notifier).state = true;
    await pumpEventQueue();
    expect(seen.read(), isTrue);
    expect(count.read(), '1');
  });
}
