// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The status of members is right soon after waking, with the pane closed and opened again meanwhile.
library;

import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/members/providers/presence_controller.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/sync/providers/sync_settling.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

const _tokens = api.TokenPair(
  userId: 'u-me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 4102444800000,
);

const _ada = api.UserProfile(
  id: 'u-ada',
  username: 'ada',
  displayName: 'Ada',
  createdAt: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (what, closeAt, openAt, liveAt) in [
    ('stays open', null, null, 1000),
    ('closed and reopened before live', 300, 600, 1000),
    ('closed before and reopened after live', 300, 2000, 1000),
    ('reopened, connect longer than the limit', 300, 600, 9000),
    ('closed after the limit, reopened after live', 2500, 9500, 9000),
  ]) {
    test('the pane $what', () {
      fakeAsync((async) {
        final client = testApi(
          (request) async => http.Response(
            jsonEncode(
              request.url.path.contains('presence')
                  ? [
                      {'user_id': 'u-ada', 'status': 'online'},
                    ]
                  : <Object>[],
            ),
            200,
          ),
          session: api.SessionStore(tokens: _tokens),
        );
        final container = ProviderContainer(
          overrides: [
            membersProvider.overrideWith((ref) async => const [_ada]),
            apiProvider.overrideWithValue(client),
            liveEventsProvider.overrideWithValue(const Stream.empty()),
          ],
        );
        void at(int ms, void Function() act) =>
            Future<void>.delayed(Duration(milliseconds: ms), act);
        container.read(syncSettlingProvider.notifier).begin();
        var pane = container.listen(presenceSeedProvider(null), (_, _) {});
        if (closeAt != null) at(closeAt, () => pane.close());
        if (openAt != null) {
          at(openAt, () {
            pane = container.listen(presenceSeedProvider(null), (_, _) {});
          });
        }
        at(liveAt, () {
          container.read(syncResyncProvider.notifier).state++;
          container.read(syncSettlingProvider.notifier).end();
          container.read(presenceControllerProvider.notifier).resync();
        });
        final last = [liveAt, openAt ?? 0].reduce((a, b) => a > b ? a : b);
        async.elapse(Duration(milliseconds: last + 500));
        final known = container.read(presenceControllerProvider)['u-ada'];
        container.dispose();
        client.close();
        async.elapse(const Duration(minutes: 1));
        expect(known, isNotNull);
      });
    });
  }
}
