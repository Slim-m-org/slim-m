// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The parts of a bot's form that are picked and not typed.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_presence.dart'
    show membersProvider;
import 'package:slimm_app/src/features/messages/widgets/bot_form_choice_field.dart';
import 'package:slimm_app/src/features/messages/widgets/bot_form_sheet.dart';
import 'package:slimm_design_system/design_system.dart';

import 'bot_form_harness.dart';

void main() {
  testWidgets('fields to pick from hold the submit until they are filled', (
    tester,
  ) async {
    final h = await pumpBotForm(
      tester,
      width: 390,
      overrides: [
        membersProvider.overrideWith(
          (ref) async => const [
            api.UserProfile(
              id: 'u7',
              username: 'ana',
              displayName: 'Ana',
              createdAt: 1,
            ),
          ],
        ),
      ],
    );
    await openBotForm(tester, h, kindsForm);
    expect(find.text('Read me'), findsOneWidget);
    expect(find.text('For the salad. Choose 2.'), findsOneWidget);
    expect(find.text('Who (optional)'), findsOneWidget);
    expect(find.text('Cherry'), findsOneWidget, reason: 'chosen beforehand');

    Future<void> tap(Finder what) async {
      await tester.ensureVisible(what);
      await tester.tap(what);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));
    }

    await tap(find.widgetWithText(AppInput, 'Pick one'));
    expect(find.text('Cherry'), findsOneWidget, reason: 'not offered again');
    expect(find.text('Red'), findsOneWidget);
    await tap(find.text('Banana'));
    expect(find.text('Pick one'), findsNothing, reason: 'two are chosen');
    expect(find.byIcon(AppIcons.radioMark.on), findsNothing);
    await tap(find.text('Left'));
    await tap(find.text('Right'));
    expect(find.byIcon(AppIcons.radioMark.on), findsOneWidget);
    expect(find.byIcon(AppIcons.radioMark.off), findsOneWidget);
    expect(submitButton(tester).disabled, isTrue, reason: 'the rules are left');
    await tap(find.bySemanticsLabel('I read the rules'));
    expect(submitButton(tester).disabled, isFalse);
    await tap(find.widgetWithText(AppInput, 'Search people'));
    await tap(find.text('Ana'));
    expect(tester.takeException(), isNull);

    await tap(find.widgetWithText(AppButton, 'Set reminder'));
    final sent = h.requests.single;
    expect(sent['fields'], {'rules': 'true'});
    expect(sent['choices'], {
      'fruit': ['c', 'b'],
      'one': ['r'],
      'who': ['u7'],
    });
    await tester.pump(botFormTimeout + const Duration(seconds: 1));
  });

  testWidgets('a limit is said only where it is less than everything', (
    tester,
  ) async {
    Future<void> show(int most) => tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: BotFormChoiceField(
              field: api.BotFormField(
                customId: 'extras',
                label: 'Extras',
                kind: api.BotFieldKind.checkboxes,
                options: fruits,
                maxValues: most,
              ),
              chosen: const [],
              ticked: false,
              enabled: true,
              onChosen: (_) {},
              onTicked: (_) {},
            ),
          ),
        ),
      ),
    );
    await show(2);
    expect(find.text('Up to 2.'), findsOneWidget);
    await show(3);
    expect(find.text('Apple'), findsOneWidget);
    expect(find.textContaining('Up to'), findsNothing);
  });

  testWidgets('something chosen that is not here says so and comes out', (
    tester,
  ) async {
    final h = await pumpBotForm(
      tester,
      overrides: [membersProvider.overrideWith((ref) async => const [])],
    );
    await openBotForm(
      tester,
      h,
      const api.BotForm(
        customId: 'gone',
        title: 'Remind me',
        submitLabel: 'Set reminder',
        fields: [
          api.BotFormField(
            customId: 'who',
            label: 'Who',
            kind: api.BotFieldKind.person,
            required: false,
            chosen: ['u9'],
          ),
        ],
      ),
    );
    expect(find.text('Not available'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel(RegExp('^Clear')));
    await tester.pump();
    expect(find.text('Not available'), findsNothing);
    await tester.tap(find.text('Set reminder'));
    await tester.pump();
    expect(h.requests.single['choices'], {'who': <String>[]});
    await tester.pump(botFormTimeout + const Duration(seconds: 1));
  });
}
