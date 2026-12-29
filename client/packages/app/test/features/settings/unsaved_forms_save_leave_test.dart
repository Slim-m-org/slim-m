// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A form whose save is on its way, or done, is left without a question; one
/// whose save failed keeps the text and asks again.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/screens/channel_settings_screen.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';
import '../channels/channel_management_harness.dart' show channel;

import 'unsaved_forms_harness.dart';

void main() {
  setUp(() {
    holdWrites = null;
    refuseWrites = false;
    storedWrites.clear();
  });
  final close = find.byTooltip('Close settings');

  for (final (pane, field, text, save) in [
    ('customize', 'Space name', 'Hearth Home', 'Save changes'),
    ('customize', 'Welcome message', 'Hello there', 'Save'),
    ('joining', 'Rules', 'No shouting.', 'Save'),
    ('space-voice', 'Wake phrase', 'hey there hearth', 'Save phrase'),
    ('retention', 'File types to compress', 'jpg, tiff', 'Save types'),
    ('emoji', 'Custom emoji limit', '40', 'Save limit'),
  ]) {
    final location = '${Routes.spaceSettings}?pane=$pane';

    testWidgets('$field: opened and closed untouched, no question', (
      tester,
    ) async {
      await openForm(tester, location);
      await press(tester, close);
      expect(find.text(discardQuestion), findsNothing);
      expect(find.text('app below'), findsOneWidget);
    });

    testWidgets('$field: no question once saved', (tester) async {
      await openForm(tester, location);
      await typeInto(tester, field, text);
      await pressSave(tester, save);
      await press(tester, close);
      expect(find.text(discardQuestion), findsNothing);
      expect(find.text('app below'), findsOneWidget);
    });

    testWidgets('$field: no question while the save runs', (tester) async {
      await openForm(tester, location);
      await typeInto(tester, field, text);
      holdWrites = Completer<void>();
      await pressSave(tester, save);
      await press(tester, close);
      expect(find.text(discardQuestion), findsNothing);
      expect(find.text('app below'), findsOneWidget);
      holdWrites!.complete();
      await pumpFrames(tester);
    });

    testWidgets('$field: a failed save keeps the text and asks again', (
      tester,
    ) async {
      await openForm(tester, location);
      await typeInto(tester, field, text);
      refuseWrites = true;
      await pressSave(tester, save);
      expect(find.text(text), findsWidgets);
      expect(
        find.byWidgetPredicate(
          (w) => w is AppErrorState && w.message.isNotEmpty,
        ),
        findsWidgets,
      );
      await press(tester, close);
      expect(find.text(discardQuestion), findsOneWidget);
    });
  }

  testWidgets('Photo file types: still asks while another switch saves', (
    tester,
  ) async {
    await openForm(tester, '${Routes.spaceSettings}?pane=retention');
    await typeInto(tester, 'File types to compress', 'jpg, tiff');
    holdWrites = Completer<void>();
    final keep = find.bySemanticsLabel(
      'Keep the original of compressed photos',
    );
    await tester.ensureVisible(keep);
    await press(tester, keep);
    await press(tester, close);
    expect(find.text(discardQuestion), findsOneWidget);
    holdWrites!.complete();
    await pumpFrames(tester);
  });

  testWidgets('Channel settings: no question while the save runs', (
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
    holdWrites = Completer<void>();
    await pressSave(tester, 'Save changes');
    await press(tester, find.byTooltip('Back to general'));
    expect(find.text(discardQuestion), findsNothing);
    expect(find.text('Channel description'), findsNothing);
    refuseWrites = true;
    holdWrites!.complete();
    await pumpFrames(tester);
  });

  testWidgets('Module access: no question while the save runs', (tester) async {
    await openForm(tester, '${Routes.adminDock}/ladder');
    final access = find.bySemanticsLabel('Remember data for ladder');
    await tester.ensureVisible(access);
    await press(tester, access);
    holdWrites = Completer<void>();
    await pressSave(tester, 'Save changes');
    await press(tester, find.byTooltip('Back to Modules'));
    expect(find.text(discardQuestion), findsNothing);
    expect(find.text('app below'), findsOneWidget);
    holdWrites!.complete();
    await pumpFrames(tester);
  });
}
