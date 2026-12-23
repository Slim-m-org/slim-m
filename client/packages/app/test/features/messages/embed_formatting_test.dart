// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot formats the text of its embeds the way it formats a message, and lines its buttons up.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/widgets/embed_card.dart';
import 'package:slimm_app/src/features/messages/widgets/message_buttons.dart';
import 'package:slimm_design_system/design_system.dart';

Widget _page(Widget child) => ProviderScope(
  child: MaterialApp(
    theme: buildTheme(Brightness.light, AppTokens.light),
    home: Scaffold(body: child),
  ),
);

void main() {
  testWidgets('stars in an embed are formatting, not text', (tester) async {
    await tester.pumpWidget(
      _page(
        const EmbedCard(
          embed: api.Embed(
            title: '*Round* one',
            description: '**Which moon is the largest?**\n@[Quiz fans] answer',
            fields: [
              api.EmbedField(name: 'Score', value: '~~3~~ 4', inline: true),
            ],
          ),
          names: EmbedNames(roleNames: {'quiz fans'}),
        ),
      ),
    );
    expect(find.text('Round one'), findsOneWidget);
    expect(find.textContaining('Which moon is the largest?'), findsOneWidget);
    expect(find.text('3 4'), findsOneWidget);
    expect(find.textContaining('*'), findsNothing);
    expect(find.text('@Quiz fans'), findsOneWidget);
  });

  testWidgets('a title that is a link stays plain', (tester) async {
    await tester.pumpWidget(
      _page(
        const EmbedCard(
          embed: api.Embed(
            title: 'See https://other.example',
            url: 'https://example.com/a',
          ),
        ),
      ),
    );
    final title = tester.widget<Text>(find.text('See https://other.example'));
    expect(title.textSpan, isNull);
  });

  testWidgets('buttons of one character are as wide as each other', (
    tester,
  ) async {
    api.MessageButton button(String label) => api.MessageButton(
      label: label,
      style: api.ComponentButtonStyle.secondary,
      customId: label,
    );
    await tester.pumpWidget(
      _page(
        MessageButtons(
          channelId: 'c',
          messageId: 'm',
          rows: [
            api.ComponentRow(buttons: [button('X'), button('-')]),
            api.ComponentRow(buttons: [button('.'), button('O')]),
          ],
        ),
      ),
    );
    double left(String label) =>
        tester.getCenter(find.text(label, findRichText: true)).dx;
    expect(left('X'), closeTo(left('.'), 0.5));
    expect(left('-'), closeTo(left('O'), 0.5));
  });
}
