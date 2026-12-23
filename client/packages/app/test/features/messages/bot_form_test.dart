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
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/messages/providers/bot_forms.dart';
import 'package:slimm_app/src/features/messages/widgets/bot_form_sheet.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_design_system/design_system.dart';

import 'bot_form_harness.dart';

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
    expect(submitButton(tester).disabled, isTrue);

    await tester.enterText(find.byType(TextField).first, 'water plants');
    await tester.pump();
    expect(submitButton(tester).disabled, isFalse);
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

  testWidgets('silence says so inline, and retry sends it again', (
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

    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(h.requests, hasLength(2));
    expect(h.requests.last['id'], h.requests.first['id']);
    await tester.pump(botFormTimeout + const Duration(seconds: 1));
  });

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
