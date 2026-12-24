// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An address that only ever answers wrongly can be used anyway, by choice,
/// for that address and this run, and another key still stops everything.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/auth/providers/foreign_answers.dart';
import 'package:slimm_app/src/features/auth/providers/server_identity_proof.dart';
import 'package:slimm_app/src/features/auth/providers/server_identity_recheck.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/identity_rig.dart';

class _FailsToSaveProofs extends InMemoryKeyStore {
  @override
  Future<KeyHandle> put(String handle, String value) {
    if (handle.startsWith('server_identity_proved:')) {
      throw const FileSystemException('disk full');
    }
    return super.put(handle, value);
  }
}

void main() {
  setUp(() => HttpOverrides.global = null);

  Future<IdentityRig> blocked({void Function(IdentityServer)? how}) async {
    final rig = await identityRig(foreignPatience: Duration.zero);
    (how ?? (server) => server.probe = VersionAnswer.badGateway)(rig.server);
    rig.container.read(syncControllerProvider.notifier);
    await rig.container.read(serverIdentityChangeProvider.future);
    return rig;
  }

  ServerIdentityChange change(IdentityRig rig) =>
      rig.container.read(serverIdentityChangeProvider.notifier);

  for (final (name, how) in <(String, void Function(IdentityServer))>[
    ('/version', (server) => server.probe = VersionAnswer.badGateway),
    ('the proof', (server) => server.proof = ProofAnswer.badGateway),
  ]) {
    test('with $name blocked nothing goes out until the choice', () async {
      final rig = await blocked(how: how);
      await rig.quiet();
      expect(rig.server.signedIn, isEmpty);
      expect(change(rig).foreignForLong, isTrue);

      change(rig).useAnyway(rig.server.url);
      await rig.untilLive();

      expect(rig.server.bearers, {'Bearer access-1'});
    });
  }

  test('the choice is for this address and this run only', () async {
    final first = await blocked();
    change(first).useAnyway(first.server.url);
    await first.untilLive();
    final answers = first.container.read(foreignAnswersProvider);
    expect(answers.accepted(first.server.url), isTrue);
    expect(answers.accepted(Uri.parse('http://127.0.0.1:1')), isFalse);

    final nextRun = await identityRig(keyStore: first.keys);
    await nextRun.keys.put(identityHandleFor(nextRun.server.url), identityKeyA);
    nextRun.server.probe = VersionAnswer.badGateway;
    nextRun.container.read(syncControllerProvider.notifier);
    await nextRun.container.read(serverIdentityChangeProvider.future);
    await nextRun.quiet();

    expect(nextRun.server.signedIn, isEmpty);
  });

  test('another key after the choice still stops everything', () async {
    final rig = await blocked();
    change(rig).useAnyway(rig.server.url);
    await rig.untilLive();
    // Lets the recheck that going live starts finish, so the next read is after the swap.
    await rig.quiet();
    await rig.container.read(serverIdentityChangeProvider.future);

    rig.server
      ..presentedKey = identityKeyB
      ..probe = VersionAnswer.answers;
    change(rig).askAgain();
    final mismatch = await rig.container.read(
      serverIdentityChangeProvider.future,
    );
    await rig.quiet();
    rig.server.signedIn.clear();
    final call = rig.container.read(apiProvider).listChannels();
    await rig.quiet();

    expect(mismatch?.presented?.publicKey, identityKeyB);
    expect(rig.server.signedIn, isEmpty);
    expect(
      await rig.keys.read(identityHandleFor(rig.server.url)),
      identityKeyA,
    );
    call.ignore();
  });

  test('accepting a missing identity while the proof is away leaves no warning '
      'and sends nothing until it is back', () async {
    final rig = await identityRig();
    rig.server.presentedKey = null;
    rig.container.read(syncControllerProvider.notifier);
    final missing = await rig.container.read(
      serverIdentityChangeProvider.future,
    );
    expect(missing, isNotNull);

    rig.server
      ..presentedKey = identityKeyA
      ..proof = ProofAnswer.badGateway;
    change(rig).acceptMissingIdentity();
    await rig.until(() => rig.server.proofsAsked > 0, 'challenged');
    final after = await rig.container.read(serverIdentityChangeProvider.future);
    await rig.quiet();
    expect(after, isNull);
    expect(rig.server.signedIn, isEmpty);

    rig.server.proof = ProofAnswer.absent;
    await rig.untilLive();
    expect(rig.server.bearers, {'Bearer access-1'});
  });

  test('a good proof that cannot be saved still lifts the hold', () async {
    final rig = await identityRig(
      realKey: true,
      keyStore: _FailsToSaveProofs(),
    );
    rig.server.probe = VersionAnswer.badGateway;
    rig.container.read(syncControllerProvider.notifier);
    await rig.container.read(serverIdentityChangeProvider.future);
    expect(change(rig).unconfirmed, isTrue);

    rig.server.probe = VersionAnswer.answers;
    await rig.untilLive();

    expect(change(rig).unconfirmed, isFalse);
  });

  test(
    'an accepted missing identity does not carry to another address',
    () async {
      final rig = await identityRig();
      final other = IdentityServer()..presentedKey = null;
      await other.start();
      addTearDown(() => other.http.close(force: true));
      await rig.keys.put(identityHandleFor(other.url), identityKeyA);
      rig.server.presentedKey = null;
      await rig.container.read(serverIdentityChangeProvider.future);
      change(rig).acceptMissingIdentity();
      expect(
        await rig.container.read(serverIdentityChangeProvider.future),
        isNull,
      );

      rig.container.read(chosenServerProvider.notifier).choose(other.url);

      expect(
        await rig.container.read(serverIdentityChangeProvider.future),
        isNotNull,
      );
    },
  );

  Future<IdentityServer> otherSpace(IdentityRig rig) async {
    final other = IdentityServer();
    await other.start();
    addTearDown(() => other.http.close(force: true));
    await rig.keys.put(identityHandleFor(other.url), identityKeyA);
    return other;
  }

  test('a choice about a Space since switched away from is dropped', () async {
    final rig = await blocked();
    final other = await otherSpace(rig);
    other.probe = VersionAnswer.badGateway;
    rig.container.read(chosenServerProvider.notifier).choose(other.url);
    await rig.container.read(serverIdentityChangeProvider.future);

    change(rig).useAnyway(rig.server.url);
    await rig.container.read(serverIdentityChangeProvider.future);
    await rig.quiet();

    final answers = rig.container.read(foreignAnswersProvider);
    expect(answers.accepted(rig.server.url), isFalse);
    expect(answers.accepted(other.url), isFalse);
    expect(other.signedIn, isEmpty);
  });

  test("one address's wrong key is not carried to the next", () async {
    final rig = await identityRig();
    final other = await otherSpace(rig);
    other.probe = VersionAnswer.badGateway;
    rig.server.presentedKey = identityKeyB;
    final mismatch = await rig.container.read(
      serverIdentityChangeProvider.future,
    );
    expect(mismatch?.about, rig.server.url);

    rig.container.read(chosenServerProvider.notifier).choose(other.url);

    expect(
      await rig.container.read(serverIdentityChangeProvider.future),
      isNull,
    );
  });

  test('only an unbroken stretch of wrong answers counts as long', () {
    var now = Duration.zero;
    final answers = ForeignAnswers(
      const Duration(minutes: 3),
      clock: () => now,
    );
    final server = Uri.parse('https://chat.example');
    void seenAt(int minutes) {
      now = Duration(minutes: minutes);
      answers.seen(server);
    }

    seenAt(0);
    seenAt(200);
    expect(answers.longFor(server), isFalse);
    seenAt(202);
    expect(answers.longFor(server), isFalse);
    seenAt(203);
    expect(answers.longFor(server), isTrue);
    seenAt(214);
    expect(answers.longFor(server), isFalse);
  });

  test('somebody trying every four minutes is still offered the way past', () {
    var now = Duration.zero;
    final answers = ForeignAnswers(
      const Duration(minutes: 3),
      clock: () => now,
    );
    final server = Uri.parse('https://chat.example');
    answers.seen(server);
    now = const Duration(minutes: 4);
    answers.seen(server);
    expect(answers.longFor(server), isTrue);
  });
}
