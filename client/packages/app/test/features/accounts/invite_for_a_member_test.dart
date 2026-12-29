// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A member who opens an invite to their own Space: signing in with the code
/// spends it for the role it grants, so an open session does not drop it
/// silently. They are asked first, so the code is kept until the shell answers it.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/providers/member_invite.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_invite_redeem.dart';
import 'package:slimm_app/src/invite_pending.dart';
import 'package:slimm_app/src/providers/providers.dart';

import 'account_host_harness.dart';

const _home = 'https://first.example';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AccountHarness h;
  late List<String> asked;
  tearDown(() => h.dispose());

  Future<void> boot() async {
    asked = [];
    h = AccountHarness(
      extraOverrides: [
        apiProvider.overrideWith((ref) {
          final built = api.SlimmApi(
            baseUrl: ref.watch(serverUrlProvider),
            session: ref.watch(sessionProvider),
            httpClient: MockClient((request) async {
              asked.add('${request.method} ${request.url.path}');
              return http.Response('', 204);
            }),
          );
          ref.onDispose(built.close);
          return built;
        }),
      ],
    );
    await h.seed(_home, user: 'ann', active: true);
    await h.boot();
  }

  test('control: signing in with the code spends it', () async {
    await boot();
    final container = h.host.active!.container;
    await redeemInviteQuietly(container.read(apiProvider), 'TEAM42');
    expect(asked, contains('POST /invites/TEAM42/redeem'));
  });

  test('opening it while signed in keeps it to ask about', () async {
    await boot();
    var joinShown = false;
    await openInvite(h.host, (
      server: Uri.parse(_home),
      code: 'TEAM42',
    ), showJoin: (_) => joinShown = true);
    await pumpEventQueueTimes();
    expect(joinShown, isFalse);
    expect(h.host.active!.container.read(memberInviteProvider), 'TEAM42');
  });
}
