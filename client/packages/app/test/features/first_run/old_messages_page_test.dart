// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The page that tells a new member of their old messages: where they came
/// from, what linking brought, and the ways that are left.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/discord_link_callback.dart';
import 'package:slimm_app/src/features/first_run/providers/first_run_controller.dart';
import 'package:slimm_app/src/features/first_run/widgets/old_messages_page.dart';
import 'package:slimm_app/src/features/settings/providers/linked_accounts.dart';
import 'package:slimm_app/src/features/settings/widgets/link_modal.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';
import 'package:slimm_design_system/design_system.dart' show dismissAppSheet;
import 'package:url_launcher/url_launcher.dart' show LaunchMode;

import '../../support/old_places_server.dart';
import '../../support/semantics_audit.dart';
import 'first_run_harness.dart';

Future<FirstRunRig> _show(
  WidgetTester tester,
  OldPlacesServer server, {
  Size size = const Size(1280, 800),
  bool Function()? isTrial,
}) => pumpFirstRun(
  tester,
  size: size,
  isTrial: isTrial,
  respond: server.answer,
  overrides: [
    liveEventsProvider.overrideWithValue(const Stream.empty()),
    initialSyncCompleteProvider.overrideWith((ref) => true),
    externalUrlLauncherProvider.overrideWithValue(
      (url, {mode = LaunchMode.platformDefault}) async => true,
    ),
  ],
);

Future<void> _linkByCode(WidgetTester tester, String service) async {
  await tester.enterText(
    find.byKey(ValueKey('link-code-field-$service')),
    'ABCDEFGHJKLMNPQRSTUVWXYZ2',
  );
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await settle(tester);
  await tester.pump(linkDoneShownFor);
  await settle(tester);
}

void main() {
  testWidgets('names the place, links it and says what came back', (
    tester,
  ) async {
    final rig = await _show(tester, OldPlacesServer.discord());
    expect(find.text(oldMessagesTitle), findsOneWidget);
    expect(find.text('Night Owls'), findsOneWidget);
    expect(find.text('Discord server'), findsOneWidget);
    expect(find.textContaining('copied from Discord.'), findsOneWidget);
    expect(find.text('Other ways'), findsOneWidget);
    expect(find.text('This was me'), findsOneWidget);
    expect(find.text('I have a code'), findsOneWidget);

    await tester.tap(find.text('Link Discord'));
    await settle(tester);
    await _linkByCode(tester, 'discord');
    expect(find.text('1,204 messages are yours again.'), findsOneWidget);
    expect(find.text('Other ways'), findsNothing);
    expect(find.text('Not now'), findsNothing);

    await tester.tap(find.text('Continue'));
    await settle(tester);
    expect(find.text(oldMessagesTitle), findsNothing);
    expect(find.text('channel:general'), findsOneWidget);
    expect(rig.container.read(firstRunControllerProvider).offered, isTrue);
  });

  testWidgets('a cancelled sign-in leaves the page as it was', (tester) async {
    await _show(tester, OldPlacesServer.discord());
    await tester.tap(find.text('Link Discord'));
    await settle(tester);
    dismissAppSheet<void>(tester.element(find.text('Code from the page')));
    await settle(tester);
    expect(find.text('Link Discord'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await settle(tester);
    expect(find.text('channel:general'), findsOneWidget);
  });

  testWidgets('an account that was not there says so and keeps the ways', (
    tester,
  ) async {
    await _show(tester, OldPlacesServer.discord(brings: null));
    await tester.tap(find.text('Link Discord'));
    await settle(tester);
    await _linkByCode(tester, 'discord');
    expect(find.textContaining('no old messages came with it'), findsOneWidget);
    expect(find.text('Link another'), findsOneWidget);
    expect(find.text('This was me'), findsOneWidget);
    expect(find.text('I have a code'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);
  });

  testWidgets('both places are told, one row each', (tester) async {
    final server = OldPlacesServer([
      OldPlace('discord', 'Night Owls', brings: 3),
      OldPlace('slack', 'Owls Inc', brings: 0),
    ]);
    await _show(tester, server);
    expect(
      find.textContaining('copied from Discord and Slack.'),
      findsOneWidget,
    );
    final discord = tester.getRect(find.text('Link Discord'));
    final slack = tester.getRect(find.text('Link Slack'));
    expect(slack.top, greaterThan(discord.bottom));
    expect(slack.center.dx, moreOrLessEquals(discord.center.dx, epsilon: 24));
  });

  testWidgets('where nothing can be linked the other ways stand alone', (
    tester,
  ) async {
    final server = OldPlacesServer([
      OldPlace('slack', 'Owls Inc', brings: 3),
    ], linking: const {});
    await _show(tester, server);
    expect(find.text('Link Slack'), findsNothing);
    expect(find.textContaining('Say who you were'), findsNWidgets(2));
    expect(find.text('Other ways'), findsNothing);
    expect(find.text('This was me'), findsOneWidget);
    expect(find.text('I have a code'), findsOneWidget);
  });

  testWidgets('a server that names no places is still answered', (
    tester,
  ) async {
    final server = OldPlacesServer([
      OldPlace('discord', 'unused', brings: 3),
    ], namesPlaces: false);
    final rig = await _show(tester, server);
    expect(find.text('Discord server'), findsOneWidget);
    expect(find.text('unused'), findsNothing);
    server.link('discord');
    refreshMyLinks(rig.container);
    await settle(tester);
    expect(find.text('Your old messages are yours again.'), findsOneWidget);
  });

  testWidgets('a web sign-in comes back to this page until it is answered', (
    tester,
  ) async {
    final rig = await _show(tester, OldPlacesServer.discord());
    final visit = Provider.family<String?, String>(
      (ref, service) => claimLinkHandBack(
        ref,
        Uri.parse('/link/$service?code=ABCDEFGHJKLMNPQRSTUVWXYZ2'),
        signedIn: true,
      ),
    );
    final settings = Routes.personalSettingsPane(connectionsPane);
    expect(rig.container.read(visit('discord')), Routes.channels);
    await settle(tester);
    await tester.pump(linkDoneShownFor);
    await settle(tester);
    expect(find.text('1,204 messages are yours again.'), findsOneWidget);

    await tester.tap(find.text('Continue'));
    await settle(tester);
    expect(rig.container.read(visit('slack')), settings);
    await settle(tester);
  });

  testWidgets('a trial account sets a password first and stays on the page', (
    tester,
  ) async {
    var isTrial = true;
    await _show(tester, OldPlacesServer.discord(), isTrial: () => isTrial);
    expect(find.text('Link Discord'), findsNothing);
    expect(find.text('This was me'), findsNothing);
    await tester.tap(find.text('Set a password'));
    await settle(tester);
    isTrial = false;
    for (final label in ['Password', 'Repeat password']) {
      await tester.enterText(
        find.bySemanticsLabel(label).last,
        'correct horse battery',
      );
    }
    await tester.pump();
    await tester.tap(find.text('Keep account'));
    await settle(tester);
    expect(find.text(oldMessagesTitle), findsOneWidget);
    expect(find.text('Link Discord'), findsOneWidget);
    expect(find.text('Set a password'), findsNothing);
  });

  testWidgets('on a phone every button is a full touch target', (tester) async {
    await _show(tester, OldPlacesServer.discord(), size: const Size(390, 844));
    final way = tester.getRect(find.text('Not now'));
    expect(way.bottom, greaterThan(760), reason: 'at the thumb');
    expect(tester.takeException(), isNull);
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
  });

  testWidgets('it is a named dialog over a hidden shell', (tester) async {
    final handle = tester.ensureSemantics();
    await _show(tester, OldPlacesServer.discord());
    expect(namedRoute(tester, oldMessagesTitle), isNotNull);
    expect(announces(tester, 'shell'), isFalse);
    handle.dispose();
  });
}
