// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A member who types or pastes an invite to their own Space under "Add a
/// server" is asked about its role, as with a tapped link.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/accounts/providers/member_invite.dart';
import 'package:slimm_app/src/providers/providers.dart';

import 'account_host_harness.dart';

const _home = 'https://first.example';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a typed invite to the Space already open is not dropped', () async {
    final h = AccountHarness();
    addTearDown(h.dispose);
    await h.seed(_home, user: 'ann', active: true);
    await h.boot();

    await h.host.beginAdd();
    final joining = h.host.active!.container;
    joining.read(chosenServerProvider.notifier).choose(Uri.parse(_home));
    joining.read(pendingInviteProvider.notifier).state = 'TEAM42';
    await pumpEventQueueTimes();

    expect(h.host.active!.account!.origin, _home);
    expect(h.host.active!.container.read(memberInviteProvider), 'TEAM42');
  });
}
