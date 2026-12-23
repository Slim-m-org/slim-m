// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The parts of a bot's form that are picked and not typed.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart'
    show myVisibleChannelsProvider;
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
    expect(find.text('Read me', findRichText: true), findsOneWidget);
    expect(find.textContaining('Update the app'), findsNothing);
    double top(String text) =>
        tester.getTopLeft(find.text(text, findRichText: true)).dy;
    expect(top('Read me'), lessThan(top('Fruit')));
    expect(top('After the fruit'), greaterThan(top('Cherry')));
    expect(top('After the fruit'), lessThan(top('One')));
    expect(top('The end'), greaterThan(top('Who (optional)')));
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
    await tap(find.text('I read the rules'));
    expect(find.byIcon(AppIcons.boxMark.on), findsOneWidget);
    await tap(find.widgetWithText(AppInput, 'Who comes?'));
    await tap(find.text('Ana'));
    expect(tester.takeException(), isNull);

    await tap(find.widgetWithText(AppButton, 'Set reminder'));
    final sent = h.requests.single;
    expect(sent['fields'], <String, Object?>{});
    expect(sent['choices'], {
      'fruit': ['c', 'b'],
      'one': ['r'],
      'rules': ['true'],
      'who': ['u7'],
    });
    await tester.pump(botFormTimeout + const Duration(seconds: 1));
  });

  testWidgets('words typed and not picked are not dropped', (tester) async {
    final h = await pumpBotForm(tester);
    await openBotForm(
      tester,
      h,
      const api.BotForm(
        customId: 'x',
        title: 'Kinds',
        submitLabel: 'Set reminder',
        fields: [
          api.BotFormField(
            customId: 'fruit',
            label: 'Fruit',
            kind: api.BotFieldKind.select,
            options: [
              api.SelectChoice(label: 'Apple', value: 'a'),
              api.SelectChoice(label: 'Apple pie', value: 'p'),
            ],
            required: false,
          ),
        ],
      ),
    );
    Future<void> turn() async {
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await tester.enterText(find.bySubtype<TextField>(), 'app');
    await turn();
    final submit = find.widgetWithText(AppButton, 'Set reminder');
    await tester.tap(submit);
    await turn();
    expect(find.textContaining('"app" is not chosen yet'), findsOneWidget);
    expect(h.requests, isEmpty);
    await tester.tap(find.byTooltip('Close'));
    await turn();
    expect(find.text('Close this form?'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await turn();

    await tester.enterText(find.bySubtype<TextField>(), 'apple ');
    await turn();
    await tester.tap(submit);
    await turn();
    expect(h.requests.single['choices'], {
      'fruit': ['a'],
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
              enabled: true,
              onChosen: (_) {},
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
            kind: api.BotFieldKind.people,
            required: false,
            defaultValues: ['u9'],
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

  testWidgets('a full list of boxes takes no more, and a list of one swaps', (
    tester,
  ) async {
    final h = await pumpBotForm(tester);
    api.BotFormField boxes(String id, int most) => api.BotFormField(
      customId: id,
      label: id,
      kind: api.BotFieldKind.checkboxes,
      options: [
        for (final name in ['a', 'b', 'c'])
          api.SelectChoice(label: '$id $name', value: name),
      ],
      maxValues: most,
    );
    await openBotForm(
      tester,
      h,
      api.BotForm(
        customId: 'boxes',
        title: 'Remind me',
        submitLabel: 'Set reminder',
        fields: [boxes('two', 2), boxes('one', 1)],
      ),
    );
    for (final option in ['two a', 'two b', 'two c', 'one a', 'one c']) {
      await tester.ensureVisible(find.text(option));
      await tester.tap(find.text(option), warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(
      tester.getSemantics(find.bySemanticsLabel('two c')),
      isSemantics(hasEnabledState: true, isEnabled: false, isChecked: false),
    );
    expect(
      tester.getRect(find.bySemanticsLabel('two b')).height,
      greaterThanOrEqualTo(48),
    );
    await tester.tap(find.text('Set reminder'));
    await tester.pump();
    expect(h.requests.single['choices'], {
      'two': ['a', 'b'],
      'one': ['c'],
    });
    await tester.pump(botFormTimeout + const Duration(seconds: 1));
  });

  testWidgets('a text shows a description the server repeats only once', (
    tester,
  ) async {
    final h = await pumpBotForm(tester);
    await openBotForm(
      tester,
      h,
      const api.BotForm(
        customId: 'why',
        title: 'Remind me',
        fields: [
          api.BotFormField(
            customId: 'why',
            label: 'Why',
            description: 'In a few words',
            placeholder: 'In a few words',
            minLength: 10,
          ),
        ],
      ),
    );
    expect(find.text('In a few words'), findsNothing);
    expect(
      find.text('In a few words. At least 10 characters.'),
      findsOneWidget,
    );
  });

  testWidgets('channels are offered by kind, categories among them', (
    tester,
  ) async {
    api.Channel channel(String name, String kind) => api.Channel(
      id: name,
      name: name,
      position: 0,
      createdAt: 1,
      kind: kind,
    );
    Future<void> show(List<String> kinds) async {
      final h = await pumpBotForm(
        tester,
        other: (request) => http.Response(
          request.url.path.endsWith('/categories')
              ? '[{"id":"k1","name":"Projects","position":0,"created_at":1}]'
              : '{}',
          200,
        ),
        overrides: [
          myVisibleChannelsProvider.overrideWith(
            (ref) async => [
              channel('general', 'text'),
              channel('lounge', 'voice'),
              channel('board', 'canvas'),
            ],
          ),
        ],
      );
      await openBotForm(
        tester,
        h,
        api.BotForm(
          customId: 'where',
          title: 'Remind me',
          fields: [
            api.BotFormField(
              customId: 'where',
              label: 'Where',
              kind: api.BotFieldKind.channels,
              channelKinds: kinds,
            ),
          ],
        ),
      );
      await tester.tap(find.widgetWithText(AppInput, 'Search channels'));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));
    }

    await show(['canvas', 'category']);
    expect(find.text('board'), findsOneWidget);
    expect(find.text('Projects'), findsOneWidget);
    expect(find.text('general'), findsNothing);
    expect(find.text('lounge'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await show(['text', 'voice']);
    expect(find.text('general'), findsOneWidget);
    expect(find.text('lounge'), findsOneWidget);
    expect(find.text('board'), findsNothing);
    expect(find.text('Projects'), findsNothing);
  });
}
