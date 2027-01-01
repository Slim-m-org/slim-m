// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A message author's name wears their highest coloured role's colour, kept
/// readable on the transcript, the default colour without one, and follows a
/// role change while the row stays on screen.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/members/widgets/role_color.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_identity.dart';
import 'package:slimm_app/src/features/messages/widgets/reply_quote.dart';
import 'package:slimm_design_system/design_system.dart';

import 'message_row_harness.dart';

api.UserProfile _author(List<int?> colours, {List<int?> exact = const []}) =>
    api.UserProfile(
      id: 'u1',
      username: 'ada',
      displayName: 'Ada',
      createdAt: 0,
      roles: [for (var i = 0; i < colours.length; i++) 'role $i'],
      roleIds: [for (var i = 0; i < colours.length; i++) 'r-$i'],
      roleColors: colours,
      roleColorsRgb: exact,
    );

/// Hard to read on a light theme, one way or another.
const _hard = [0xFFFFFF, 0xFFD1DC, 0xFFFF00, 0xFF0000, 0x808080, 0x3355FF];

Future<BatchProfilesController> _pump(
  WidgetTester tester,
  api.UserProfile author, {
  bool mentionsMe = false,
}) async {
  late BatchProfilesController controller;
  await tester.pumpWidget(
    harness(
      MessageRow(
        message: message(authorId: author.id, replyToId: 'm0'),
        grouped: false,
        showNewDivider: false,
        replyTo: message(id: 'm0', authorId: author.id),
        extras: MessageExtras(mentionsMe: mentionsMe),
        knownUsernames: const {},
        actions: noActions,
        editing: false,
        callbacks: MessageRowCallbacks(
          onRetry: () {},
          onDiscard: () {},
          onPickReaction: (_) {},
          onReactionTap: (_) {},
          onVote: (_) {},
          onSubmitEdit: (_) {},
          onCancelEdit: () {},
        ),
      ),
      overrides: [
        batchProfilesControllerProvider.overrideWith((ref) {
          controller = BatchProfilesController(ref);
          return controller;
        }),
      ],
    ),
  );
  controller.state = {...controller.state, author.id: author};
  await tester.pump();
  return controller;
}

Color? _nameColour(WidgetTester tester) => tester
    .widget<Text>(
      find.descendant(
        of: find.byKey(MessageRowHeader.headerKey),
        matching: find.text('Ada'),
      ),
    )
    .style
    ?.color;

/// The replied-to author's, in the quote above the row.
Color? _quotedColour(WidgetTester tester) {
  final line = find.descendant(
    of: find.byKey(ReplyQuote.quoteKey),
    matching: find.textContaining('Ada', findRichText: true),
  );
  final paragraph = tester.renderObject<RenderParagraph>(line.first);
  Color? colour;
  paragraph.text.visitChildren((span) {
    if (span is TextSpan && (span.text ?? '').contains('Ada')) {
      colour = span.style?.color ?? paragraph.text.style?.color;
    }
    return colour == null;
  });
  return colour;
}

void main() {
  testWidgets('the name wears the top coloured role, readable', (tester) async {
    await _pump(tester, _author(const [null, 0, 6]));

    final colour = _nameColour(tester)!;
    expect(
      HSLColor.fromColor(colour).hue,
      closeTo(HSLColor.fromColor(rolePalette[0].color).hue, 1),
    );
    expect(
      contrastRatio(colour, AppTokens.light.surfaceBase),
      greaterThanOrEqualTo(4.5),
    );
  });

  for (final mentionsMe in [false, true]) {
    final row = mentionsMe ? 'a row that mentions you' : 'an ordinary row';
    testWidgets('any colour reads on $row, hovered or not', (tester) async {
      const tokens = AppTokens.light;
      final fills = [
        mentionsMe ? tokens.mentionRowFill : tokens.surfaceBase,
        tokens.rowHoverFillOnBase,
      ];
      final controller = await _pump(
        tester,
        _author(const [6]),
        mentionsMe: mentionsMe,
      );
      for (final rgb in _hard) {
        controller.state = {
          ...controller.state,
          'u1': _author(const [6], exact: [rgb]),
        };
        await tester.pump();
        for (final fill in fills) {
          for (final name in [_nameColour(tester)!, _quotedColour(tester)!]) {
            expect(
              contrastRatio(name, fill),
              greaterThanOrEqualTo(4.5),
              reason: '${rgb.toRadixString(16)} on $fill',
            );
          }
        }
      }
    });
  }

  testWidgets('no coloured role keeps the default author colour', (
    tester,
  ) async {
    await _pump(tester, _author(const [null]));
    expect(_nameColour(tester), AppTokens.light.textPrimary);
  });

  testWidgets('a role change repaints the name in place', (tester) async {
    final controller = await _pump(tester, _author(const [1]));
    final before = _nameColour(tester);

    controller.state = {
      ...controller.state,
      'u1': _author(const [6]),
    };
    await tester.pump();

    expect(_nameColour(tester), isNot(before));
    expect(
      HSLColor.fromColor(_nameColour(tester)!).hue,
      closeTo(HSLColor.fromColor(rolePalette[6].color).hue, 1),
    );
  });
}
