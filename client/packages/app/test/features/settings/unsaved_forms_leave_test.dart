// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Leaving a settings form with typed or switched but unsaved edits asks first,
/// whichever form it is: Space profile, welcome message, rules, a module's
/// access, a channel's general settings, the wake phrase, photo file types and
/// the emoji limit.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/screens/channel_settings_screen.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/toasts.dart';
import 'package:slimm_app/src/routing/routes.dart';

import '../../support/async_wait.dart';
import '../../support/invite_sheet.dart';
import '../channels/channel_management_harness.dart' show channel;

import 'unsaved_forms_harness.dart';

void main() {
  setUp(() {
    holdWrites = null;
    refuseWrites = false;
    storedWrites.clear();
  });
  final close = find.byTooltip('Close settings');
  final otherPane = find.text('Storage');
  final otherTab = find.text('Joining');

  testWidgets('A phone back asks once, keeps, then leaves a linked page', (
    tester,
  ) async {
    await openForm(tester, '${Routes.spaceSettings}?pane=welcome');
    tester.view.physicalSize = const Size(390, 844);
    await pumpFrames(tester);
    await typeInto(tester, 'Rules', 'No shouting.');

    await tester.binding.handlePopRoute();
    await pumpFrames(tester, frames: 30);
    expect(find.text(discardQuestion), findsOneWidget);
    await press(tester, find.text('Keep editing'));
    expect(find.text('No shouting.'), findsWidgets);

    await tester.binding.handlePopRoute();
    await pumpFrames(tester, frames: 30);
    await press(tester, find.text('Discard').last);
    expect(find.text('No shouting.'), findsNothing);
    expect(find.text('app below'), findsOneWidget);
  });

  for (final (way, leave) in [
    ('closing settings', close),
    ('opening another pane', otherPane),
  ]) {
    testWidgets('Space profile: $way asks about a typed name', (tester) async {
      await openForm(tester, '${Routes.spaceSettings}?pane=customize');
      await typeInto(tester, 'Space name', 'Hearth Home');
      expect(find.text('Save changes'), findsOneWidget);

      await press(tester, leave.first);
      expect(find.text(discardQuestion), findsOneWidget);
    });

    testWidgets('Welcome message: $way asks about a typed message', (
      tester,
    ) async {
      await openForm(tester, '${Routes.spaceSettings}?pane=welcome');
      await typeInto(tester, 'Welcome message', 'Hello there');

      await press(tester, leave.first);
      expect(find.text(discardQuestion), findsOneWidget);
    });

    testWidgets('Rules: $way asks about typed rules', (tester) async {
      await openForm(tester, '${Routes.spaceSettings}?pane=welcome');
      await typeInto(tester, 'Rules', 'No shouting.');

      await press(tester, leave.first);
      expect(find.text(discardQuestion), findsOneWidget);
    });
  }

  testWidgets('opening another tab asks, and Keep editing stays on this one', (
    tester,
  ) async {
    await openForm(tester, '${Routes.spaceSettings}?pane=welcome');
    await typeInto(tester, 'Rules', 'No shouting.');

    await press(tester, otherTab);
    expect(find.text(discardQuestion), findsOneWidget);
    await press(tester, find.text('Keep editing'));
    expect(find.text('No shouting.'), findsWidgets);

    await press(tester, otherTab);
    await press(tester, find.text('Discard').last);
    expect(find.text('No shouting.'), findsNothing);
    expect(find.text('Who can join'), findsOneWidget);
  });

  testWidgets('a new invite leads to the list, and not past unsaved rules', (
    tester,
  ) async {
    await openForm(
      tester,
      '${Routes.spaceSettings}?pane=welcome',
      permissions: Perm.manageServer | Perm.createInvite,
    );
    await typeInto(tester, 'Rules', 'No shouting.');
    await openInviteSheet(tester);
    await submitInvite(tester);
    expect(find.text(discardQuestion), findsOneWidget);
    await press(tester, find.text('Keep editing'));
    expect(find.text('No shouting.'), findsWidgets);
    expect(find.text('Your new invite'), findsNothing);
    final notices = ProviderScope.containerOf(
      tester.element(find.text('No shouting.').first),
    ).read(toastsProvider);
    expect(notices.map((n) => n.message), [
      'Invite created. It is on the Invites tab.',
    ]);
    await tester.pump(ToastsController.defaultDuration);

    await press(tester, find.text('Invites'));
    await press(tester, find.text('Discard').last);
    expect(find.textContaining('/invite/FRESH'), findsOneWidget);
  });

  testWidgets('Two drafts on one pane ask once, and either alone still asks', (
    tester,
  ) async {
    await openForm(tester, '${Routes.spaceSettings}?pane=welcome');
    await typeInto(tester, 'Rules', 'No shouting.');
    await typeInto(tester, 'Welcome message', 'Hello there');

    await press(tester, close);
    expect(find.text(discardQuestion), findsOneWidget);
    await press(tester, find.text('Keep editing'));
    expect(find.text(discardQuestion), findsNothing);

    await typeInto(tester, 'Welcome message', '');
    await press(tester, close);
    expect(find.text(discardQuestion), findsOneWidget);
    await press(tester, find.text('Discard').last);
    expect(find.text('app below'), findsOneWidget);
  });

  testWidgets('A system back with two drafts on a route asks once', (
    tester,
  ) async {
    await openForm(
      tester,
      Routes.channelSettings,
      extra: ChannelSettingsRouteArgs(
        channel: channel('c1', 'general'),
        wasOpen: false,
      ),
    );
    await typeInto(tester, 'Channel description', 'All the news');
    await typeInto(tester, 'Channel name', 'news');

    await tester.binding.handlePopRoute();
    await pumpFrames(tester, frames: 30);
    expect(find.text(discardQuestion), findsOneWidget);
    await press(tester, find.text('Discard').last);
    expect(find.text(discardQuestion), findsNothing);
    expect(find.text('Channel description'), findsNothing);
  });

  testWidgets('Photo formats: closing asks about typed formats', (
    tester,
  ) async {
    await openForm(tester, '${Routes.spaceSettings}?pane=retention');
    await typeInto(tester, 'Photo formats', 'jpg, tiff');

    await press(tester, close);
    expect(find.text(discardQuestion), findsOneWidget);
  });

  testWidgets('Emoji limit: closing asks about a typed limit', (tester) async {
    await openForm(tester, '${Routes.spaceSettings}?pane=emoji');
    await typeInto(tester, 'Custom emoji limit', '40');

    await press(tester, close);
    expect(find.text(discardQuestion), findsOneWidget);
  });

  testWidgets('First-run setup: its sections never ask', (tester) async {
    await openForm(tester, setupStep);
    await typeInto(tester, 'Rules', 'No shouting.');

    await tester.binding.handlePopRoute();
    await pumpFrames(tester, frames: 30);
    expect(find.text(discardQuestion), findsNothing);
    expect(find.text('app below'), findsOneWidget);
  });

  testWidgets('Module access: going back asks about a flipped switch', (
    tester,
  ) async {
    await openForm(tester, Routes.adminDockModule('ladder'));
    final access = find.bySemanticsLabel('Remember data for ladder');
    await tester.ensureVisible(access);
    await press(tester, access);
    expect(find.text('Save changes'), findsOneWidget);

    await press(tester, find.byTooltip('Back to Modules'));
    expect(find.text(discardQuestion), findsOneWidget);
  });

  testWidgets('Channel settings: going back asks about a typed description', (
    tester,
  ) async {
    await openForm(
      tester,
      Routes.channelSettings,
      extra: ChannelSettingsRouteArgs(
        channel: channel('c1', 'general'),
        wasOpen: false,
      ),
    );
    await typeInto(tester, 'Channel description', 'All the news');

    await press(tester, find.byTooltip('Back to general'));
    expect(find.text(discardQuestion), findsOneWidget);
  });
}
