// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A proxy answering for a server that is away is no answer: no warning, nothing
/// signed in is sent, and the session carries on once the server is back.
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/auth/providers/server_identity_proof.dart';
import 'package:slimm_app/src/features/auth/providers/server_identity_recheck.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';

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
    await rig.until(() => rig.status == SyncStatus.offline, 'went offline');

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
}
