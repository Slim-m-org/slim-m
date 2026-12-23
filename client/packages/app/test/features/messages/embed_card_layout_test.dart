// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where the parts of a bot's embed stand: the small picture beside the text,
/// the fields side by side or one below the other with the whole width.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/emoji/providers/emoji_catalog_provider.dart';
import 'package:slimm_app/src/features/emoji/widgets/custom_emoji_image.dart';
import 'package:slimm_app/src/features/messages/providers/link_preview.dart';
import 'package:slimm_app/src/features/messages/widgets/embed_card.dart';
import 'package:slimm_app/src/features/messages/widgets/proxied_image.dart';
import 'package:slimm_app/src/features/messages/widgets/thumbnail_frame.dart';
import 'package:slimm_design_system/design_system.dart';

const _phone = Size(390, 844);
const _desktop = Size(1000, 900);

Future<void> _pump(
  WidgetTester tester,
  api.Embed embed, {
  Size size = _desktop,
  double scale = 1,
  EmbedNames names = const EmbedNames(),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        linkPreviewImageBytesProvider.overrideWith((ref, token) async => null),
        customEmojiImageProvider.overrideWith(
          (ref, id) => Future.error(StateError('none')),
        ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: EmbedCard(embed: embed, names: names),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Rect _text(WidgetTester tester, String text) =>
    tester.getRect(find.textContaining(text, findRichText: true).first);

api.EmbedField _field(int i, {bool inline = true}) =>
    api.EmbedField(name: 'Name $i', value: 'Value $i', inline: inline);

void main() {
  final thumbnail = find.bySubtype<ThumbnailFrame>();

  for (final (where, size) in [('desktop', _desktop), ('phone', _phone)]) {
    for (final hasPicture in [false, true]) {
      testWidgets('$where: the small picture is at the top right beside the '
          'text${hasPicture ? ', a large one below' : ''}', (tester) async {
        await _pump(
          tester,
          api.Embed(
            title: 'Now playing',
            description: 'A song with quite a long name. ' * 4,
            fields: [_field(1)],
            thumbnailToken: 'small',
            imageToken: hasPicture ? 'large' : null,
          ),
          size: size,
        );
        expect(tester.takeException(), isNull);
        final small = tester.getRect(thumbnail);
        final title = _text(tester, 'Now playing');
        expect(small.size, const Size(80, 80));
        expect(small.top, closeTo(title.top, AppSpacing.s4));
        expect(small.left, greaterThan(_text(tester, 'A song').right));
        if (!hasPicture) return;
        final pictures = find.bySubtype<ProxiedImage>();
        expect(pictures, findsNWidgets(2));
        final large = tester.getRect(pictures.last);
        expect(large.top, greaterThanOrEqualTo(small.bottom));
      });
    }
  }

  testWidgets('fields stand side by side, three at most', (tester) async {
    await _pump(
      tester,
      api.Embed(fields: [for (var i = 0; i < 4; i++) _field(i)]),
    );
    final tops = [for (var i = 0; i < 4; i++) _text(tester, 'Name $i').top];
    expect(tops[1], tops[0]);
    expect(tops[2], tops[0]);
    expect(tops[3], greaterThan(tops[0]));
  });

  testWidgets('a field with nothing beside it has the whole width', (
    tester,
  ) async {
    final words = 'a value of many words ' * 3;
    await _pump(
      tester,
      api.Embed(
        fields: [
          api.EmbedField(name: 'First', value: words, inline: true),
          api.EmbedField(name: 'Second', value: words, inline: true),
        ],
      ),
      size: const Size(300, 844),
    );
    final value = _text(tester, 'a value');
    expect(_text(tester, 'Second').top, greaterThan(value.bottom));
    expect(value.width, greaterThan(200));
  });

  testWidgets('the name of a field is read as its value is', (tester) async {
    await _pump(
      tester,
      const api.Embed(
        fields: [
          api.EmbedField(
            name: '**Score** :coin: <t:0:D>',
            value: ':coin: 4',
            inline: true,
          ),
        ],
      ),
      names: const EmbedNames(customEmoji: {'coin': 'e1'}),
    );
    expect(find.bySubtype<CustomEmojiImage>(), findsNWidgets(2));
    expect(find.textContaining('*', findRichText: true), findsNothing);
    expect(find.textContaining('<t:', findRichText: true), findsNothing);
  });

  testWidgets('everything fits a phone with text twice as large', (
    tester,
  ) async {
    await _pump(
      tester,
      api.Embed(
        title: 'Now playing',
        description: 'Read [the rules](https://example.com/rules)',
        thumbnailToken: 'small',
        fields: [for (var i = 0; i < 3; i++) _field(i)],
      ),
      size: _phone,
      scale: 2,
    );
    expect(tester.takeException(), isNull);
    expect(find.textContaining('example.com'), findsWidgets);
  });
}
