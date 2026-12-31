// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An invite link from outside the app, in every state the app can be in when
/// it arrives: each ends at the invite, never at nothing.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_app/src/deep_links.dart';
import 'package:slimm_app/src/features/accounts/providers/member_invite.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_app/src/routing/routes.dart';

import 'account_host_harness.dart';

const _a = 'https://first.example';
const _b = 'https://second.example';

Uri _invite(String server) => Uri.parse(
  'slimm://join?server=${Uri.encodeQueryComponent(server)}&code=abc234',
);

GoRouter _lightRouter() => GoRouter(
  initialLocation: Routes.channels,
  routes: [
    for (final path in [Routes.channels, Routes.onboarding, Routes.signIn])
      GoRoute(path: path, builder: (_, _) => const SizedBox()),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AccountHarness h;
  late StreamController<Uri> links;
  late StreamController<Uri> forwarded;
  late int raised;

  setUp(() {
    // Single subscription, as the plugin's own: a link that launched the app waits in it.
    links = StreamController<Uri>();
    forwarded = StreamController<Uri>();
    raised = 0;
    h = AccountHarness(
      extraOverrides: [
        deepLinkUrisProvider.overrideWithValue(links.stream),
        routerProvider.overrideWith((ref) => _lightRouter()),
      ],
    );
  });

  tearDown(() async {
    await links.close();
    await forwarded.close();
    await h.dispose();
  });

  Future<void> start() async {
    await h.boot();
    addTearDown(
      DeepLinkListener.start(
        h.host.active!.container,
        forwarded: forwarded.stream,
        bringForward: () async => raised++,
      ).dispose,
    );
    await pumpEventQueueTimes();
  }

  void expectJoinFlow() {
    final container = h.host.active!.container;
    expect(container.read(tappedInviteProvider), (
      server: Uri.parse(_a),
      code: 'abc234',
    ));
    expect(
      container.read(routerProvider).routeInformationProvider.value.uri.path,
      Routes.onboarding,
    );
  }

  test('signed out: the join flow holds it', () async {
    await start();
    links.add(_invite(_a));
    await pumpEventQueueTimes();
    expectJoinFlow();
  });

  test('not running: the link that launched the app is not lost', () async {
    links.add(_invite(_a));
    await start();
    expectJoinFlow();
  });

  test('a second copy hands its link to the running one', () async {
    await start();
    forwarded.add(_invite(_a));
    await pumpEventQueueTimes();
    expectJoinFlow();
  });

  test(
    'signed in elsewhere: the join flow opens beside that account',
    () async {
      await h.seed(_b, user: 'bea', active: true);
      await start();
      links.add(_invite(_a));
      await pumpEventQueueTimes();
      expect(h.host.adding, isTrue);
      expectJoinFlow();
      expect(h.host.runtimeFor(_b)?.signedIn, isTrue);
    },
  );

  group('with the form of that invite on screen', () {
    /// As the join flow leaves it once the Space was chosen.
    Future<void> onForm() async {
      await start();
      final container = h.host.active!.container;
      container.read(chosenServerProvider.notifier).choose(Uri.parse('$_a/'));
      container.read(pendingInviteProvider.notifier).state = 'abc234';
      container.read(routerProvider).go(Routes.signIn);
      await pumpEventQueueTimes();
    }

    test('the same link again leaves what was typed alone', () async {
      await onForm();
      links.add(_invite(_a));
      await pumpEventQueueTimes();
      final container = h.host.active!.container;
      expect(container.read(tappedInviteProvider), isNull);
      expect(
        container.read(routerProvider).routeInformationProvider.value.uri.path,
        Routes.signIn,
      );
      expect(raised, 1);
    });

    test('an invite to another Space takes its place', () async {
      await onForm();
      links.add(_invite(_b));
      await pumpEventQueueTimes();
      expect(
        h.host.active!.container.read(tappedInviteProvider)?.server,
        Uri.parse(_b),
      );
    });

    test('and so does the same one once the form is gone', () async {
      await onForm();
      h.host.active!.container.read(routerProvider).go(Routes.onboarding);
      await pumpEventQueueTimes();
      links.add(_invite(_a));
      await pumpEventQueueTimes();
      expectJoinFlow();
    });
  });

  test('already a member: the Space open here answers it', () async {
    await h.seed(_a, user: 'ann', active: true);
    await start();
    links.add(_invite(_a));
    await pumpEventQueueTimes();
    expect(h.host.adding, isFalse);
    expect(h.host.active!.container.read(memberInviteProvider), 'abc234');
  });

  test('another account on screen: the right one comes up', () async {
    await h.seed(_a, user: 'ann');
    await h.seed(_b, user: 'bea', active: true);
    await start();
    expect(h.host.active!.account!.origin, _b);
    links.add(_invite(_a));
    await pumpEventQueueTimes();
    expect(h.host.active!.account!.origin, _a);
    expect(h.host.active!.container.read(memberInviteProvider), 'abc234');
  });

  test('a link of the system brings the window up, one handed over has '
      'done so already', () async {
    await start();
    links.add(_invite(_a));
    await pumpEventQueueTimes();
    expect(raised, 1);
    forwarded.add(_invite(_a));
    await pumpEventQueueTimes();
    expect(raised, 1);
  });
}
