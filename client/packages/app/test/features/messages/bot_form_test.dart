// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The form a bot opens for a press: it appears wherever the member is, holds
/// a submit until the required fields are filled, and closes when the bot
/// answers the submission.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_by_id_provider.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/messages/providers/bot_forms.dart';
import 'package:slimm_app/src/features/messages/widgets/bot_form_sheet.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_data/data.dart' show Channel;
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_fonts.dart' show loadRealFonts;
import '../channels/channel_management_harness.dart' show channel;
import 'bot_form_harness.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var turn = 0; turn < 6; turn++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

bool _caretIn(WidgetTester tester, int field) => tester
    .state<EditableTextState>(find.bySubtype<EditableText>().at(field))
    .widget
    .focusNode
    .hasFocus;

void main() {
  testWidgets('a form frame opens the form wherever the member is', (
    tester,
  ) async {
    final h = await pumpBotForm(tester);
    expect(find.text('Remind me'), findsNothing);
    await openBotForm(tester, h);

    expect(find.text('Remind me'), findsOneWidget);
    expect(find.text('What'), findsOneWidget);
    expect(find.text('Note (optional)'), findsOneWidget);
    expect(find.text('weekly'), findsOneWidget, reason: 'prefilled value');
  });

  testWidgets('submit waits for the required field, then sends every field', (
    tester,
  ) async {
    final h = await pumpBotForm(tester);
    await openBotForm(tester, h);
    await tester.tap(find.widgetWithText(AppButton, 'Set reminder'));
    await tester.pump();
    expect(h.requests, isEmpty);
    expect(find.text('Fill this in.'), findsOneWidget);
    expect(find.bySemanticsLabel('What: Fill this in.'), findsOneWidget);
    await tester.pump();
    expect(_caretIn(tester, 0), isTrue);

    // Enter with something missing keeps the caret where the text is missing.
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(_caretIn(tester, 0), isTrue);

    await tester.enterText(find.byType(TextField).first, 'water plants');
    await tester.pump();
    expect(find.text('Fill this in.'), findsNothing);
    await tester.tap(find.widgetWithText(AppButton, 'Set reminder'));
    await tester.pump();

    expect(h.paths.single, '/channels/c1/interactions/i1/submit');
    expect(h.requests.single['fields'], {
      'what': 'water plants',
      'note': 'weekly',
    });
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(
      find.text('Remind me'),
      findsOneWidget,
      reason: 'stays until answered',
    );

    h.events.add(
      api.InteractionAnswered(
        interactionId: h.requests.single['id'] as String,
        channelId: 'c1',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Remind me'), findsNothing);
  });

  for (final (width, height, scale) in [
    (390.0, 508.0, 2.0),
    (360.0, 360.0, 1.3),
    (844.0, 260.0, 1.0),
  ]) {
    testWidgets('Submit goes up to what is missing at $width x $height', (
      tester,
    ) async {
      await tester.runAsync(loadRealFonts);
      final h = await pumpBotForm(tester, width: width);
      tester.view.physicalSize = Size(width, height);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await openBotForm(tester, h);
      final last = find.bySubtype<TextField>().last;
      await tester.ensureVisible(last);
      await _settle(tester);
      expect(find.bySemanticsLabel('Close').hitTestable(), findsOneWidget);
      await tester.tap(find.widgetWithText(AppButton, 'Set reminder'));
      await _settle(tester);
      final view = tester.getRect(find.bySubtype<SingleChildScrollView>().last);
      final missing = tester.getRect(find.bySubtype<TextField>().first);
      expect(missing.top, greaterThanOrEqualTo(view.top));
      expect(missing.top, lessThan(view.bottom));
      expect(_caretIn(tester, 0), isTrue);
    });
  }

  testWidgets('an answer to some other press leaves the form open', (
    tester,
  ) async {
    final h = await pumpBotForm(tester);
    await openBotForm(tester, h);
    await tester.enterText(find.byType(TextField).first, 'x');
    await tester.pump();
    await tester.tap(find.widgetWithText(AppButton, 'Set reminder'));
    await tester.pump();

    h.events.add(
      const api.InteractionAnswered(interactionId: 'other', channelId: 'c1'),
    );
    await tester.pump();
    expect(find.text('Remind me'), findsOneWidget);
    await tester.pump(botFormTimeout + const Duration(seconds: 1));
  });

  testWidgets('silence says what was sent, and offers no second send', (
    tester,
  ) async {
    final h = await pumpBotForm(tester);
    await openBotForm(tester, h);
    await tester.enterText(find.byType(TextField).first, 'x');
    await tester.pump();
    await tester.tap(find.widgetWithText(AppButton, 'Set reminder'));
    await tester.pump();
    await tester.pump(botFormTimeout + const Duration(seconds: 1));

    expect(find.byType(AppErrorState), findsOneWidget);
    expect(find.textContaining('did not answer'), findsOneWidget);
    expect(find.text('Remind me'), findsOneWidget, reason: 'nothing is lost');

    expect(find.textContaining('were sent'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    expect(submitButton(tester).disabled, isTrue);
    expect(h.requests, hasLength(1));
    for (final field in tester.widgetList<TextField>(
      find.bySubtype<TextField>(),
    )) {
      expect((field.enabled, field.readOnly), (true, true));
    }
    await tester.tap(find.text('Close form'));
    await _settle(tester);
    expect(find.text('Remind me'), findsNothing, reason: 'nothing to ask');
  });

  testWidgets('answers that did not arrive are sent again as the same ones', (
    tester,
  ) async {
    final h = await pumpBotForm(tester, status: 500);
    await openBotForm(tester, h);
    await tester.enterText(find.bySubtype<TextField>().first, 'x');
    await tester.tap(find.widgetWithText(AppButton, 'Set reminder'));
    await _settle(tester);
    await tester.ensureVisible(find.text('Retry'));
    await tester.tap(find.text('Retry'));
    await _settle(tester);
    expect(h.requests, hasLength(2));
    expect(h.requests.last['id'], h.requests.first['id']);
  });

  testWidgets('a bot that is away keeps the form and what was typed', (
    tester,
  ) async {
    final h = await pumpBotForm(tester, status: 409, code: 'bot_away');
    await openBotForm(tester, h);
    await tester.enterText(find.bySubtype<TextField>().first, 'water them');
    await tester.tap(find.widgetWithText(AppButton, 'Set reminder'));
    await _settle(tester);
    expect(
      find.textContaining('That bot is offline right now'),
      findsOneWidget,
    );
    expect(find.text('water them'), findsOneWidget);
    expect(submitButton(tester).disabled, isFalse);
  });

  testWidgets('a form that was sent before says so', (tester) async {
    final h = await pumpBotForm(tester, status: 409);
    await openBotForm(tester, h);
    await tester.enterText(find.bySubtype<TextField>().first, 'x');
    await tester.tap(find.widgetWithText(AppButton, 'Set reminder'));
    await _settle(tester);
    expect(find.textContaining('was sent before'), findsOneWidget);
    expect(submitButton(tester).disabled, isTrue);
  });

  testWidgets('closed during a send that fails, it stays with its text', (
    tester,
  ) async {
    final gate = Completer<void>();
    final h = await pumpBotForm(tester, status: 500, hold: gate.future);
    await openBotForm(tester, h);
    await tester.enterText(find.bySubtype<TextField>().first, 'a long story');
    await tester.tap(find.widgetWithText(AppButton, 'Set reminder'));
    await tester.pump();
    await tester.tap(find.byTooltip('Close'));
    await _settle(tester);
    expect(find.text('Closing once this is sent.'), findsOneWidget);
    gate.complete();
    await _settle(tester);
    expect(find.text('a long story'), findsOneWidget);
    expect(find.textContaining('Could not send the form'), findsOneWidget);
    expect(find.text('Closing once this is sent.'), findsNothing);
  });

  testWidgets('closed during a send, it closes once that is through', (
    tester,
  ) async {
    final gate = Completer<void>();
    final h = await pumpBotForm(tester, hold: gate.future);
    await openBotForm(tester, h);
    await tester.enterText(find.bySubtype<TextField>().first, 'a long story');
    await tester.tap(find.widgetWithText(AppButton, 'Set reminder'));
    await tester.pump();
    await tester.tap(find.byTooltip('Close'));
    await _settle(tester);
    await tester.tap(find.byTooltip('Close'));
    await _settle(tester);
    expect(find.textContaining('still being sent'), findsOneWidget);
    gate.complete();
    await _settle(tester);
    expect(find.textContaining('still being sent'), findsNothing);
    expect(find.text('Remind me'), findsNothing);
  });

  for (final (width, height, scale) in [
    (390.0, 508.0, 2.0),
    (360.0, 360.0, 1.3),
    (844.0, 190.0, 1.0),
  ]) {
    testWidgets('an error leaves room for the fields at $width x $height', (
      tester,
    ) async {
      await tester.runAsync(loadRealFonts);
      final h = await pumpBotForm(tester, width: width, status: 500);
      await openBotForm(tester, h);
      final field = find.bySubtype<TextField>().first;
      await tester.tap(field);
      await tester.enterText(field, 'the plants');
      // The keyboard opens after the field was touched.
      tester.view.physicalSize = Size(width, height);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _settle(tester);
      expect(
        tester
            .state<EditableTextState>(find.bySubtype<EditableText>().first)
            .widget
            .focusNode
            .hasFocus,
        isTrue,
        reason: 'the field keeps the caret',
      );
      final submit = find.widgetWithText(AppButton, 'Set reminder');
      await tester.tap(submit);
      await _settle(tester);
      expect(tester.takeException(), isNull);
      expect(tester.getRect(submit).bottom, lessThanOrEqualTo(height));
      final view = tester.getRect(find.bySubtype<SingleChildScrollView>().last);
      expect(view.height, greaterThan(60));
      final error = tester.getRect(find.bySubtype<AppErrorState>());
      expect(error.top, lessThan(view.bottom));
      await tester.ensureVisible(field);
      await _settle(tester);
      expect(tester.getRect(field).overlaps(view), isTrue);
      expect(find.text('the plants'), findsOneWidget);
    });
  }

  testWidgets('a bot that answers after the timeout still closes the form', (
    tester,
  ) async {
    final h = await pumpBotForm(tester);
    await openBotForm(tester, h);
    await tester.enterText(find.byType(TextField).first, 'x');
    await tester.pump();
    await tester.tap(find.widgetWithText(AppButton, 'Set reminder'));
    await tester.pump();
    await tester.pump(botFormTimeout + const Duration(seconds: 1));
    expect(find.textContaining('did not answer'), findsOneWidget);

    h.events.add(
      api.InteractionAnswered(
        interactionId: h.requests.single['id'] as String,
        channelId: 'c1',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Remind me'), findsNothing);
  });

  testWidgets(
    'a form arriving in an idle app schedules the frame that shows it',
    (tester) async {
      final h = await pumpBotForm(tester);
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse);
      h.events.add(
        const api.InteractionForm(
          interactionId: 'i1',
          channelId: 'c1',
          form: remindForm,
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(tester.binding.hasScheduledFrame, isTrue);
    },
  );

  testWidgets('the form says a bot opened it and where the input goes', (
    tester,
  ) async {
    final h = await pumpBotForm(tester);
    await openBotForm(tester, h);
    expect(find.textContaining('opened by a bot'), findsOneWidget);
    expect(find.textContaining('not to slim-m'), findsOneWidget);
  });

  for (final width in [1280.0, 390.0]) {
    testWidgets('the form has one close button at $width wide', (tester) async {
      final h = await pumpBotForm(tester, width: width);
      await openBotForm(tester, h);
      expect(find.byTooltip('Close'), findsOneWidget);
    });
  }

  testWidgets('the form names the bot that opened it', (tester) async {
    final h = await pumpBotForm(
      tester,
      overrides: [
        userProfileProvider('b1').overrideWith(
          (ref) async => const api.UserProfile(
            id: 'b1',
            username: 'reminders',
            displayName: 'Reminders',
            createdAt: 0,
          ),
        ),
      ],
    );
    h.events.add(
      const api.InteractionForm(
        interactionId: 'i1',
        channelId: 'c1',
        botId: 'b1',
        form: remindForm,
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.textContaining('opened by Reminders'), findsOneWidget);
  });

  testWidgets('a channel that is gone says so, and offers no retry', (
    tester,
  ) async {
    final row = StreamController<Channel?>.broadcast();
    addTearDown(row.close);
    final h = await pumpBotForm(
      tester,
      status: 403,
      overrides: [
        channelByIdProvider.overrideWith((ref, String id) => row.stream),
      ],
    );
    await openBotForm(tester, h);
    row.add(channel('c1', 'general'));
    await _settle(tester);
    await tester.enterText(find.bySubtype<TextField>().first, 'x');
    row.add(null);
    await _settle(tester);
    await tester.tap(find.widgetWithText(AppButton, 'Set reminder'));
    await _settle(tester);
    expect(find.textContaining('channel is gone'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('a form the server no longer has is explained inline', (
    tester,
  ) async {
    final h = await pumpBotForm(tester, status: 404);
    await openBotForm(tester, h);
    await tester.enterText(find.byType(TextField).first, 'x');
    await tester.pump();
    await tester.tap(find.widgetWithText(AppButton, 'Set reminder'));
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('no longer available'), findsOneWidget);
    expect(find.text('Remind me'), findsOneWidget);
  });

  for (final width in [1280.0, 390.0]) {
    testWidgets('what was entered is not lost without a question at $width', (
      tester,
    ) async {
      final h = await pumpBotForm(tester, width: width);
      Future<void> settle() async {
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 200));
        }
      }

      Future<void> outside() async {
        await tester.tapAt(const Offset(4, 4));
        await settle();
      }

      await openBotForm(tester, h);
      await outside();
      expect(find.text('Remind me'), findsNothing, reason: 'nothing entered');
      await openBotForm(tester, h);
      await tester.enterText(find.widgetWithText(AppInput, 'weekly'), 'daily');
      await tester.pump();
      await outside();
      expect(find.text('Close this form?'), findsOneWidget);
      await tester.tap(find.text('Keep editing'));
      await settle();
      expect(find.text('daily'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await settle();
      await tester.tap(find.text('Close form'));
      await settle();
      expect(find.text('Remind me'), findsNothing);
      expect(h.requests, isEmpty);
    });
  }

  testWidgets('the form fits a phone', (tester) async {
    final h = await pumpBotForm(tester, width: 390);
    await openBotForm(tester, h);
    expect(find.text('Remind me'), findsOneWidget);
    expect(tester.takeException(), isNull);
    final size = tester.getSize(find.widgetWithText(AppButton, 'Set reminder'));
    expect(size.height, greaterThanOrEqualTo(AppSizes.rowTouch));
  });

  test('forms wait in the provider until the gate takes them', () async {
    final events = StreamController<api.ServerEvent>.broadcast();
    addTearDown(events.close);
    final container = ProviderContainer(
      overrides: [liveEventsProvider.overrideWithValue(events.stream)],
    );
    addTearDown(container.dispose);
    container.read(botFormsProvider);
    events.add(
      const api.InteractionForm(
        interactionId: 'i1',
        channelId: 'c1',
        form: remindForm,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    final taken = container.read(botFormsProvider.notifier).takeAll();
    expect(taken.single.interactionId, 'i1');
    expect(container.read(botFormsProvider), isEmpty);
  });
}
