// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An invite opened for a Space this device still lists but is signed out of
/// has to be there on the sign-in screen the person lands on.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/invite_pending.dart';
import 'package:slimm_app/src/providers/providers.dart';

import 'account_host_harness.dart';

const _here = 'https://first.example';
const _filed = 'https://second.example';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AccountHarness h;

  /// The steps of the router's own `onServerChosen`, after the link opened the join flow.
  Future<void> openAndChoose(Uri server) async {
    await openInvite(h.host, (server: server, code: 'abc'), showJoin: (_) {});
    final joining = h.host.active!.container;
    final invite = joining.read(tappedInviteProvider)!;
    joining.read(chosenServerProvider.notifier).choose(invite.server);
    joining.read(pendingInviteProvider.notifier).state = invite.code;
    await pumpEventQueueTimes();
  }

  setUp(() async {
    h = AccountHarness();
    await h.seed(_here, user: 'ann', active: true);
    await h.seed(_filed);
    await h.boot();
  });
  tearDown(() => h.dispose());

  test('control: an invite to a Space not listed yet is kept', () async {
    await openAndChoose(Uri.parse('https://third.example'));
    expect(h.host.active!.container.read(pendingInviteProvider), 'abc');
  });

  test('an invite to a listed Space that is signed out is kept', () async {
    await openAndChoose(Uri.parse(_filed));
    expect(h.host.active!.account!.origin, _filed);
    expect(h.host.active!.container.read(pendingInviteProvider), 'abc');
  });
}
