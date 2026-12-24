// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A proxy answering for a server that is away is no answer: no warning, nothing
/// signed in is sent, and the session carries on once the server is back.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/auth/providers/server_identity_proof.dart';
import 'package:slimm_app/src/features/auth/providers/server_identity_recheck.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/sync/providers/sync_failure.dart';

import '../../support/identity_rig.dart';

void main() {
  setUp(() => HttpOverrides.global = null);

  Future<void> holdsThenReturns(IdentityRig rig, void Function() back) async {
    rig.container.read(syncControllerProvider.notifier);
    final mismatch = await rig.container.read(
      serverIdentityChangeProvider.future,
    );
    await rig.until(() => rig.status == SyncStatus.offline, 'went offline');
    await rig.quiet();

    expect(mismatch, isNull);
    expect(rig.server.signedIn, isEmpty);
    expect(rig.server.socketsOpened, 0);
    expect(rig.container.read(sessionProvider).isSignedIn, isTrue);

    back();
    await rig.untilLive();

    expect(rig.server.bearers, {'Bearer access-1'});
    expect(
      rig.container.read(serverIdentityChangeProvider).valueOrNull,
      isNull,
    );
  }

  for (final answer in [
    VersionAnswer.serverError,
    VersionAnswer.badGateway,
    VersionAnswer.gatewayTimeout,
    VersionAnswer.notFoundPage,
    VersionAnswer.webPage,
    VersionAnswer.empty,
  ]) {
    test('a pinned server answered for with ${answer.name} is waited for, '
        'not warned about', () async {
      final rig = await identityRig();
      rig.server.probe = answer;

      await holdsThenReturns(
        rig,
        () => rig.server.probe = VersionAnswer.answers,
      );
    });
  }

  test('a proxy error on the proof is waited for, though the key was proven '
      'before', () async {
    final rig = await identityRig(realKey: true);
    await rig.keys.put(
      identityProofHandleFor(rig.server.url),
      rig.server.presentedKey!,
    );
    rig.server.proof = ProofAnswer.badGateway;

    await holdsThenReturns(rig, () => rig.server.proof = ProofAnswer.signs);
  });

  test('another key behind the outage still stops the app', () async {
    final rig = await identityRig();
    rig.server.probe = VersionAnswer.badGateway;
    rig.container.read(syncControllerProvider.notifier);
    await rig.container.read(serverIdentityChangeProvider.future);

    rig.server
      ..presentedKey = identityKeyB
      ..probe = VersionAnswer.answers;
    await rig.until(
      () =>
          rig.container
              .read(serverIdentityChangeProvider)
              .valueOrNull
              ?.presented
              ?.publicKey ==
          identityKeyB,
      'warned',
    );
    await rig.quiet();

    expect(rig.server.signedIn, isEmpty);
  });

  /// A call of each kind that carries the session, after sync has had its own tries.
  Future<void> expectNothingSent(IdentityRig rig) async {
    final client = rig.container.read(apiProvider);
    await expectLater(client.refresh(), throwsA(isA<TransportException>()));
    await expectLater(
      client.listChannels(),
      throwsA(isA<TransportException>()),
    );
    await rig.quiet();
    expect(rig.server.signedIn, isEmpty);
    expect(rig.server.refreshes, 0);
    expect(rig.server.socketsOpened, 0);
  }

  for (final then in [VersionAnswer.busy, VersionAnswer.hangsUp]) {
    test('after a proxy error, ${then.name} lifts nothing', () async {
      final rig = await identityRig();
      rig.server.probe = VersionAnswer.badGateway;
      rig.container.read(syncControllerProvider.notifier);
      await rig.container.read(serverIdentityChangeProvider.future);

      rig.server.probe = then;
      final reads = rig.server.versionReads;
      await rig.until(() => rig.server.versionReads > reads + 1, 'asked again');

      await expectNothingSent(rig);
      expect(
        rig.container.read(serverIdentityChangeProvider).valueOrNull,
        isNull,
      );

      rig.server.probe = VersionAnswer.answers;
      await rig.untilLive();
    });
  }

  test(
    'a copied key whose proof is held back lets no call through meanwhile',
    () async {
      final rig = await identityRig(realKey: true);
      rig.container.read(syncControllerProvider.notifier);
      await rig.untilLiveAndRechecked();
      final client = rig.container.read(apiProvider);
      final change = rig.container.read(serverIdentityChangeProvider.notifier);

      rig.server.probe = VersionAnswer.badGateway;
      change.askAgain();
      await rig.container.read(serverIdentityChangeProvider.future);
      expect(change.unconfirmed, isTrue);
      rig.server.signedIn.clear();

      rig.server
        ..proof = ProofAnswer.forges
        ..proofHeld = Completer<void>()
        ..probe = VersionAnswer.answers;
      final asked = rig.server.proofsAsked;
      change.askAgain();
      final checking = rig.container.read(serverIdentityChangeProvider.future);
      await rig.until(() => rig.server.proofsAsked > asked, 'challenged');
      final call = client.listChannels();
      await rig.quiet();
      expect(rig.server.signedIn, isEmpty);

      rig.server.proofHeld!.complete();
      expect(await checking, isNotNull);
      await rig.quiet();
      expect(rig.server.signedIn, isEmpty);
      call.ignore();
    },
  );

  test(
    'a 5xx to the challenge waits though the key was never proven',
    () async {
      final rig = await identityRig();
      rig.server.proof = ProofAnswer.badGateway;

      await holdsThenReturns(rig, () => rig.server.proof = ProofAnswer.absent);
    },
  );

  test('a call waiting on a warning is not sent on the choice alone', () async {
    final rig = await identityRig();
    rig.server.presentedKey = identityKeyB;
    await rig.container.read(serverIdentityChangeProvider.future);
    final call = rig.container.read(apiProvider).listChannels();
    final refused = expectLater(call, throwsA(isA<TransportException>()));

    rig.server.proof = ProofAnswer.badGateway;
    await rig.trustPresentedKey();
    await refused;

    expect(rig.server.signedIn, isEmpty);
  });

  test('something else answering for long is said, and only that', () async {
    final rig = await identityRig(foreignPatience: Duration.zero);
    rig.server.probe = VersionAnswer.badGateway;
    rig.container.read(syncControllerProvider.notifier);
    SyncFailure? failure() => rig.container.read(syncFailureProvider);
    await rig.until(() => failure() == SyncFailure.foreign, 'said so');

    rig.server.probe = VersionAnswer.hangsUp;
    await rig.until(() => failure() == SyncFailure.unreachable, 'went back');

    rig.server.probe = VersionAnswer.answers;
    await rig.untilLive();
    expect(failure(), isNull);
  });

  test('a short outage is only offline', () async {
    final rig = await identityRig();
    rig.server.probe = VersionAnswer.badGateway;
    rig.container.read(syncControllerProvider.notifier);
    await rig.until(() => rig.status == SyncStatus.offline, 'went offline');
    await rig.quiet();

    expect(rig.container.read(syncFailureProvider), SyncFailure.unreachable);
  });
}
