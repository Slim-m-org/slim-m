// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A private thread alerts those in it and whoever is mentioned, as the server's push does, and
/// not a manager who only could look in. The channel it is under decides about its mute.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;

import '../../support/message_alert_policy_rig.dart';

void main() {
  late AlertRig rig;

  Future<void> wire(AlertRig next) async {
    rig = next;
    await rig.start();
    addTearDown(rig.dispose);
  }

  // The server marks every message for those in the thread as mentioning them.
  api.Message toOneInIt() =>
      alertMessage('private-1', 'hello', mentionsMe: true);
  api.Message toOneWhoLooksOn() => alertMessage('private-1', 'hello');

  test('a manager who is not in it hears nothing', () async {
    await wire(AlertRig());
    expect(await alertsFor(rig, toOneWhoLooksOn()), isFalse);
  });

  test('not even with the channel or the thread set to everything', () async {
    for (final loud in ['group-1', 'private-1']) {
      await wire(AlertRig(overrides: {loud: 'everything'}));
      expect(await alertsFor(rig, toOneWhoLooksOn()), isFalse, reason: loud);
    }
  });

  test('somebody in it is told, also under Mentions only', () async {
    for (final account in ['everything', 'mentions']) {
      await wire(AlertRig(account: account));
      final alert = await rig.policy.evaluate(toOneInIt());
      expect(alert?.mentionsSelf, isTrue, reason: account);
      expect(alert?.isThread, isFalse, reason: 'the rail has a row for it');
    }
    expect(rig.threadParentRequests, isEmpty, reason: 'its row says it');
  });

  test('having written there once does not count as being in it', () async {
    await wire(AlertRig());
    await rig.store.applyMessage(
      alertMessage('private-1', 'mine', authorId: 'me'),
    );
    expect(await alertsFor(rig, toOneWhoLooksOn()), isFalse);
  });

  test('a silent post tells who is in it and chose every message', () async {
    final silent = alertMessage('private-1', 'report', silent: true);
    for (final (people, told) in [
      (['alice', 'me'], true),
      (['alice'], false),
      (null, false),
    ]) {
      await wire(
        AlertRig(overrides: {'private-1': 'everything'})..threadPeople = people,
      );
      final alert = await rig.policy.evaluate(silent);
      expect(alert != null, told, reason: '$people');
      expect(alert?.mentionsSelf ?? false, isFalse);
    }

    await wire(
      AlertRig()
        ..automated = {'alice': 'bot'}
        ..threadPeople = ['me'],
    );
    expect(await alertsFor(rig, silent), isFalse, reason: 'a bot by default');
    expect(rig.threadPeopleRequests, 0, reason: 'nobody had to be asked');
  });

  test('muting the channel, its category or the thread silences it', () async {
    for (final muted in ['group-1', 'private-1']) {
      await wire(AlertRig(overrides: {muted: 'nothing'}));
      expect(await alertsFor(rig, toOneInIt()), isFalse, reason: muted);
    }
    await wire(AlertRig()..mutedCategories = {'cat-1'});
    expect(await alertsFor(rig, toOneInIt()), isFalse, reason: 'the category');
  });

  test('the thread itself may be louder than its muted channel', () async {
    await wire(
      AlertRig(overrides: {'group-1': 'nothing', 'private-1': 'mentions'}),
    );
    expect(await alertsFor(rig, toOneInIt()), isTrue);
  });

  test('a snooze that lets the channel through lets its threads', () async {
    final later = DateTime.now().add(const Duration(hours: 1));
    for (final (let, told) in [('group-1', true), ('voice-1', false)]) {
      await wire(
        AlertRig()
          ..snoozeUntil = later.millisecondsSinceEpoch
          ..allowedWhileSnoozed = [let],
      );
      expect(await alertsFor(rig, toOneInIt()), told, reason: let);
    }
  });
}
