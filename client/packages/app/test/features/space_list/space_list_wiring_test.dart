// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the app tells the keeper, and that a Space which is not the official
/// one gets nothing out of it, whatever it claims (decision 0174).
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' hide Device;
import 'package:slimm_app/src/features/accounts/providers/person_departure.dart';
import 'package:slimm_app/src/features/auth/widgets/change_password_section.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_departures.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_providers.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_records.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_state.dart';
import 'package:slimm_app/src/features/space_list/widgets/space_list_question.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../accounts/account_host_harness.dart'
    show connectedCall, testCallProvider;
import 'space_list_app_rig.dart';
import 'space_list_rig.dart'
    show Device, ListServer, games, listOf, password, space;

const _gate = SpaceListQuestionGate(child: Text('the shell'));
const _asks = 'first.example remembers your Spaces';

void main() {
  testWidgets('signing in to the official Space asks before anything shows', (
    tester,
  ) async {
    final app = await SpaceListApp.start(tester, on: false);
    await app.first.plant(listOf([games]), userId: 'ann');
    noteSignedIn(
      app.containerOf(firstOrigin).read,
      username: 'ann',
      password: password,
    );
    await app.settle(tester);
    expect(app.keeper.offered, isEmpty);
    await app.show(tester, _gate);
    expect(find.text(_asks), findsOneWidget);
    expect(
      find.textContaining('The Spaces already on this device are saved there'),
      findsOneWidget,
    );
    expect(app.first.writes, 0);
    await app.tap(tester, find.text('Show them'));
    expect([for (final s in app.keeper.offered) s.name], ['Games']);
    expect(find.text(_asks), findsNothing);
  });

  testWidgets('"Not now" leaves it all as it was', (tester) async {
    final app = await SpaceListApp.start(tester, on: false);
    await app.first.plant(listOf([games]), userId: 'ann');
    await app.show(tester, _gate);
    noteSignedIn(
      app.containerOf(firstOrigin).read,
      username: 'ann',
      password: password,
    );
    await app.settle(tester);
    await app.tap(tester, find.text('Not now'));
    expect(find.text(_asks), findsNothing);
    expect(app.keeper.saved.on, isFalse);
    expect(app.first.writes, 0);
  });

  testWidgets('any other Space gets nothing and changes nothing', (
    tester,
  ) async {
    for (final on in [true, false]) {
      final app = await SpaceListApp.start(tester, on: on);
      final other = app.servers[secondOrigin]!;
      await other.plant(listOf([space('Trap')]), userId: 'bea');
      final before = app.keeper.saved.toJson();
      await app.show(tester, _gate);
      final read = app.containerOf(secondOrigin).read;
      for (final answer in <http.Response? Function(http.Request)?>[
        null,
        (_) => http.Response('', 307, headers: {'location': firstOrigin}),
      ]) {
        other.instead = answer;
        noteSignedIn(read, username: 'bea', password: password);
        await app.settle(tester);
        final asked = app.first.asked.length;
        app.events[secondOrigin]!.add(const SpaceListChanged());
        await app.settle(tester);
        expect(
          app.first.asked,
          hasLength(asked),
          reason: 'its word is nothing',
        );
        await app.run(
          tester,
          () =>
              notePasswordChanged(read, current: password, next: 'another one'),
        );
        await app.run(tester, () => forgetPersonOnDevice(read, 'bea'));
        await app.settle(tester);
      }
      expect(other.asked, isEmpty);
      expect(app.first.writes, 0);
      expect(app.keeper.asks, isFalse);
      expect(find.textContaining('remembers your Spaces'), findsNothing);
      expect(app.keeper.saved.toJson(), before);
      await app.show(tester, const SizedBox());
    }
  });

  test('only the very address is the official one', () {
    final host = Device(ListServer()).keeper.host;
    expect(host.isOfficial('https://home.example'), isTrue);
    for (final other in [
      'http://home.example',
      'https://home.example:8443',
      'https://home.example.evil.test',
      'https://www.home.example',
      'https://h\u{43e}me.example',
    ]) {
      expect(host.isOfficial(other), isFalse, reason: other);
    }
  });

  testWidgets('a changed password locks the list again before it says so', (
    tester,
  ) async {
    final app = await SpaceListApp.start(tester);
    const next = 'long-enough-1';
    app.first.instead = (request) {
      switch (request.url.path) {
        case '/auth/totp':
          return jsonHttpResponse({
            'enabled': false,
            'pending': false,
            'recovery_codes_remaining': 0,
            'policy': 'optional',
            'confirmed_at': null,
          });
        case '/auth/password':
          app.first.password = next;
          return http.Response('', 204);
      }
      return null;
    };
    await app.show(tester, const ChangePasswordSection());
    await app.tap(tester, find.widgetWithText(AppButton, 'Change'));
    for (final (label, typed) in [
      ('Current password', password),
      ('New password', next),
      ('Repeat new password', next),
    ]) {
      await tester.enterText(find.bySemanticsLabel(label).last, typed);
    }
    await tester.pump();
    await app.tap(tester, find.widgetWithText(AppButton, 'Change password'));
    expect(find.text('Password changed.'), findsOneWidget);
    app.first.instead = null;
    final late = Device(app.first)..userId = 'ann';
    late.signIn(space('Home'));
    expect(await late.keeper.turnOn(next), isTrue);
    expect(late.offered, contains('Games'));
  });

  testWidgets('signing out there for good forgets the list here', (
    tester,
  ) async {
    final app = await SpaceListApp.start(tester);
    await app.run(
      tester,
      () => forgetPersonOnDevice(app.containerOf(firstOrigin).read, 'ann'),
    );
    expect(app.keeper.saved.userId, isNull);
    expect(await app.h.keys.read(spaceListHandle), isNull);
  });

  testWidgets('a removal elsewhere arrives at once, and says so', (
    tester,
  ) async {
    final app = await SpaceListApp.start(tester);
    await app.removeElsewhere(tester, secondOrigin);
    expect(app.accounts, [firstOrigin]);
    await app.openSwitcher(tester);
    expect(
      find.text('second.example\nSigned out by another device'),
      findsOneWidget,
    );
  });

  testWidgets('a Space whose server has not answered is not left', (
    tester,
  ) async {
    final app = await SpaceListApp.start(tester, answering: false);
    await app.removeElsewhere(tester, secondOrigin);
    expect(
      app.keeper.saved.records.of(secondOrigin)!.state,
      SpaceRecordState.gone,
    );
    expect(app.accounts, contains(secondOrigin));
    await tester.pump(SpaceListDepartures.retry);
    expect(app.accounts, contains(secondOrigin), reason: 'nor a minute later');
    await app.run(tester, app.keeper.turnOff);
    await tester.pump(SpaceListDepartures.retry);
  });

  testWidgets('a draft, an unsent message or a call holds it back', (
    tester,
  ) async {
    final app = await SpaceListApp.start(tester);
    final container = app.containerOf(secondOrigin);
    final store = await app.run(
      tester,
      () => container.read(storeProvider.future),
    );
    Future<void> stays(String why) async {
      await app.run(tester, app.keeper.sync);
      await app.settle(tester);
      expect(app.accounts, contains(secondOrigin), reason: why);
    }

    await app.run(tester, () => store.saveDraft('c1', 'half a word', now: 1));
    await app.removeElsewhere(tester, secondOrigin);
    await stays('a draft');

    await app.run(tester, () async {
      await store.addPending(
        id: 'm1',
        channelId: 'c1',
        authorId: 'bea',
        content: 'not out yet',
      );
      await store.saveDraft('c1', '', now: 2);
    });
    await stays('an unsent message');

    container.read(testCallProvider.notifier).state = connectedCall;
    await app.run(tester, () => store.discardUnsent('m1'));
    await stays('a call');

    container.read(testCallProvider.notifier).state = const VoiceFlags();
    await app.run(tester, app.keeper.sync);
    await app.settle(tester);
    expect(app.accounts, [firstOrigin]);
  });
}
