// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where a sign-out lands, and whose server hears an invite code.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/accounts/providers/account_services.dart';
import 'package:slimm_app/src/features/accounts/providers/member_invite.dart';
import 'package:slimm_app/src/providers/providers.dart';

import 'account_host_harness.dart';

const _first = 'https://first.example';
const _second = 'https://second.example';
const _third = 'https://third.example';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('sign-out passes over a Space whose session is over', () async {
    final h = AccountHarness();
    addTearDown(h.dispose);
    await h.seed(_second);
    await h.seed(_first, user: 'ann', active: true);
    await h.seed(_third, user: 'cat');
    await h.boot();
    await signOutHere(h.host.active!.container.read);
    await pumpEventQueueTimes();
    expect(h.host.active!.account!.origin, _third);
  });

  test('with three signed in, only the one on screen is signed out', () async {
    final h = AccountHarness();
    addTearDown(h.dispose);
    await h.seed(_first, user: 'ann');
    await h.seed(_second, user: 'bea', active: true);
    await h.seed(_third, user: 'cat');
    await h.boot();
    await signOutHere(h.host.active!.container.read);
    await pumpEventQueueTimes();
    expect([
      for (final r in h.host.accounts) (r.account!.origin, r.signedIn),
    ], unorderedEquals([(_first, true), (_third, true)]));
    expect(await h.keys.read('slimm.session.$_second'), isNull);
  });

  test('a single Space stays listed, signed out', () async {
    final h = AccountHarness();
    addTearDown(h.dispose);
    await h.seed(_first, user: 'ann', active: true);
    await h.boot();
    await signOutHere(h.host.active!.container.read);
    await pumpEventQueueTimes();
    expect(h.host.active!.account!.origin, _first);
    expect(h.host.active!.signedIn, isFalse);
  });

  test('the next person here is not asked about the invite', () async {
    final h = AccountHarness();
    addTearDown(h.dispose);
    await h.seed(_first, user: 'ann', active: true);
    await h.boot();
    final container = h.host.active!.container;
    container.read(memberInviteProvider.notifier).state = 'TEAM42';
    container.read(sessionProvider).clear();
    await pumpEventQueueTimes();
    expect(container.read(memberInviteProvider), isNull);
  });
}
