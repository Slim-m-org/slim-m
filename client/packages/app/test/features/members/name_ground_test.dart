// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Names in every kind of colour, on every row they are drawn in, on every
/// theme the app comes with, over each theme's own picture as well.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/widgets/name_ground.dart';
import 'package:slimm_app/src/features/members/widgets/role_color.dart';
import 'package:slimm_design_system/design_system.dart';

const _folder = 'assets/themes';

/// What drawing in whole steps of 1/255 may take from a ratio.
const _step = 0.06;

typedef _Look = ({
  AppTokens tokens,
  AppBackgroundStyle? style,
  List<Color> under,
});

/// The app's own themes, plain, and the official ones with their pictures.
final Map<String, _Look> _looks = {
  for (final (name, tokens) in const [
    ('light', AppTokens.light),
    ('dark', AppTokens.dark),
    ('true black', AppTokens.trueBlack),
    ('mocha', AppTokens.mocha),
    ('soft', AppTokens.soft),
    ('forest', AppTokens.forest),
    ('halloween', AppTokens.halloween),
  ])
    name: (tokens: tokens, style: null, under: const []),
  for (final entry in _official) entry['id'] as String: _lookOf(entry),
};

final _official =
    ((jsonDecode(File('$_folder/index.json').readAsStringSync())
                as Map<String, dynamic>)['themes']
            as List)
        .cast<Map<String, dynamic>>();

_Look _lookOf(Map<String, dynamic> entry) {
  final document = parseThemeFile(
    File('$_folder/${entry['theme']}').readAsStringSync(),
  ).document!;
  final picture = entry['picture'] as Map<String, dynamic>?;
  if (picture == null) {
    return (tokens: document.tokens, style: null, under: const []);
  }
  final [darkest, lightest] = [
    for (final hex in picture['range'] as List)
      Color(0xFF000000 | int.parse((hex as String).substring(1), radix: 16)),
  ];
  final style = AppBackgroundStyle.readable(
    document.tokens,
    document.picture!,
    PictureRange(darkest, lightest),
  );
  return (
    tokens: document.tokens,
    style: style,
    under: [
      for (final spot in [darkest, lightest])
        Color.lerp(spot, document.tokens.surfaceBase, style.layerDim)!,
    ],
  );
}

final List<int> _colours = [
  for (var hue = 0; hue < 360; hue += 30)
    for (final saturation in [0.3, 0.7, 1.0])
      for (final lightness in [0.08, 0.3, 0.5, 0.7, 0.93])
        rgbOfColour(
          HSLColor.fromAHSL(1, hue.toDouble(), saturation, lightness).toColor(),
        ),
  for (final grey in [0x00, 0x23, 0x60, 0x80, 0xA8, 0xFF]) grey * 0x010101,
];

/// Everything a name can really lie on in [ground], as the screen draws it.
List<Color> _fills(_Look look, NameGround ground) {
  final (:tokens, :style, :under) = look;
  List<Color> pane(Color surface, Color Function(AppBackgroundVeil) through) =>
      style == null
      ? [surface]
      : [
          for (final layer in under)
            Color.alphaBlend(
              through(
                AppBackgroundVeil(style: style, base: tokens.surfaceBase),
              ),
              layer,
            ),
        ];
  final chat = pane(
    tokens.surfaceBase,
    (veil) => veil.chat(tokens.surfaceBase, 0),
  );
  final hovered = [
    for (final fill in chat) Color.alphaBlend(tokens.rowHoverFill, fill),
  ];
  return switch (ground) {
    NameGround.message => [...chat, ...hovered],
    NameGround.mention => [tokens.mentionRowFill, ...hovered],
    NameGround.notice => [tokens.surfaceSunken],
    NameGround.member => [
      ...pane(tokens.surfaceSunken, (veil) => veil.panel(tokens.surfaceSunken)),
      tokens.surfaceRaised,
    ],
    NameGround.tickedMember => [tokens.accentSoft],
  };
}

Future<BuildContext> _under(WidgetTester tester, _Look look) async {
  await tester.pumpWidget(
    Theme(
      data: buildTheme(
        look.tokens.surfaceBase.computeLuminance() < 0.5
            ? Brightness.dark
            : Brightness.light,
        look.tokens,
      ),
      child: AppBackgroundScope(
        paneAlpha: look.style == null ? null : kBackgroundPaneAlpha,
        child: const SizedBox(key: Key('row')),
      ),
    ),
  );
  return tester.element(find.byKey(const Key('row')));
}

void main() {
  test('there are pictures among the themes', () {
    expect(_looks.values.where((look) => look.style != null), hasLength(8));
  });

  for (final MapEntry(key: theme, value: look) in _looks.entries) {
    testWidgets('every name reads on every row of $theme', (tester) async {
      final context = await _under(tester, look);
      for (final row in NameGround.values) {
        final grounds = row.of(context);
        final fills = _fills(look, row);
        for (final rgb in _colours) {
          final online = roleNameColor((index: 6, rgb: rgb), grounds)!;
          final names = [
            online,
            if (row == NameGround.member || row == NameGround.tickedMember)
              offlineNameColor(
                online,
                neutral: look.tokens.textSecondary,
                grounds: grounds,
              ),
          ];
          for (final name in names) {
            for (final fill in fills) {
              expect(
                contrastRatio(name, fill),
                greaterThanOrEqualTo(4.5 - _step),
                reason: '${rgb.toRadixString(16)}, ${row.name}, $fill',
              );
            }
          }
        }
      }
    });

    test('every dot can be found on every row of $theme', () {
      final tokens = look.tokens;
      final surfaces = [tokens.surfaceBase, tokens.surfaceRaised];
      for (final rgb in _colours) {
        for (final fills in [
          surfaces,
          [tokens.accentSoft],
        ]) {
          final dot = roleDotColor((index: 6, rgb: rgb), tokens, fills);
          for (final fill in fills) {
            expect(
              contrastRatio(dot, fill),
              greaterThanOrEqualTo(2),
              reason: rgb.toRadixString(16),
            );
          }
        }
      }
    });
  }

  test('a pale role stays apart from the vivid one of its hue', () {
    Color on(AppTokens tokens, int rgb) =>
        roleNameColor((index: 6, rgb: rgb), [tokens.surfaceBase])!;
    double strength(Color colour) {
      final parts = [colour.r, colour.g, colour.b]..sort();
      return parts.last - parts.first;
    }

    for (final (tokens, pale, vivid) in [
      (AppTokens.light, 0xFFF0F0, 0xFF0000),
      (AppTokens.light, 0xFFD1DC, 0xE8112D),
      (AppTokens.light, 0xFFFFCC, 0xFFFF00),
      (AppTokens.dark, 0x260000, 0xFF0000),
      (AppTokens.dark, 0x000080, 0x0000FF),
    ]) {
      expect(
        strength(on(tokens, pale)),
        lessThan(strength(on(tokens, vivid)) * 0.6),
        reason: pale.toRadixString(16),
      );
    }
  });
}
