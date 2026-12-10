// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Law 2 of docs/design/desktop-vs-mobile.md: at phone width every control a
/// finger presses has a 44x44 hit area. Each case hit-tests the area around
/// the control rather than reading the size of its icon or text.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/routing/close_screen.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_alternatives.dart';
import 'package:slimm_app/src/features/messages/widgets/author_profile_tap_target.dart';
import 'package:slimm_app/src/features/messages/widgets/message_context_menu.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';
import 'package:slimm_app/src/features/members/widgets/profile_colour_field.dart';
import 'package:slimm_app/src/features/messages/widgets/reply_quote.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_select_row.dart';
import 'package:slimm_app/src/widgets/color_swatch_row.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import 'message_row_harness.dart';
import '../../touch_hit_support.dart';

const _author = api.UserProfile(
  id: 'author-1',
  username: 'priya',
  displayName: 'Priya',
  createdAt: 0,
);

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _pump(
  WidgetTester tester,
  Widget home, {
  List<Override> overrides = const [],
}) async {
  _phone(tester);
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: home,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

MessageRow _row({Message? replyTo}) => MessageRow(
  message: replyTo == null
      ? message()
      : Message(
          id: 'm2',
          channelId: 'c1',
          authorId: 'author-1',
          authorDisplayName: 'Priya',
          seq: 6,
          content: 'a reply',
          createdAt: 1700000000000,
          replyToId: replyTo.id,
          pending: false,
          failed: false,
        ),
  grouped: false,
  showNewDivider: false,
  knownUsernames: const {},
  actions: noActions,
  editing: false,
  replyTo: replyTo,
  callbacks: MessageRowCallbacks(
    onRetry: noop,
    onDiscard: noop,
    onPickReaction: (_) {},
    onReactionTap: (_) {},
    onVote: (_) {},
    onSubmitEdit: (_) {},
    onCancelEdit: noop,
    onReplyTap: noop,
  ),
);

List<Override> get _resolved => [
  userProfileProvider('author-1').overrideWith((ref) async => _author),
];

void main() {
  testWidgets('the back button in an app bar', (tester) async {
    await _pump(
      tester,
      Scaffold(
        appBar: AppBar(
          leading: const BackToButton(tooltip: 'Back', fallback: '/'),
        ),
      ),
    );
    expectTouchTarget(tester, find.byType(AppIconButton));
  });

  testWidgets('the avatar and the author name open a profile', (tester) async {
    await _pump(tester, Scaffold(body: _row()), overrides: _resolved);
    final targets = find.byType(AuthorProfileTapTarget);
    expect(targets, findsNWidgets(2));
    expectTouchTarget(
      tester,
      targets.first,
      alignment: Alignment.topLeft,
      reason: 'avatar',
    );
  });

  testWidgets('a finger tap on the author name opens the profile', (
    tester,
  ) async {
    await _pump(tester, Scaffold(body: _row()), overrides: _resolved);
    await tester.tap(find.text('Priya').first);
    await tester.pumpAndSettle();
    expect(find.text('Message'), findsOneWidget);
  });

  testWidgets('a long press on the author name still opens the message menu', (
    tester,
  ) async {
    await _pump(
      tester,
      Scaffold(
        body: MessageContextMenuRegion(
          content: 'hello',
          actions: noActions,
          onPickReaction: (_) {},
          child: _row(),
        ),
      ),
      overrides: _resolved,
    );
    await tester.longPress(find.text('Priya').first);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Copy text'), findsOneWidget);
    expect(find.text('Message'), findsNothing);
  });

  testWidgets('the reply quote keeps its height at touch density', (
    tester,
  ) async {
    Future<double> quoteHeight(Size size) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: _resolved,
          child: MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            home: Scaffold(
              body: _row(replyTo: message(content: 'the parent')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester.getSize(find.byType(ReplyQuote)).height;
    }

    final desktop = await quoteHeight(const Size(1280, 800));
    final phone = await quoteHeight(const Size(390, 844));
    expect(
      phone,
      desktop,
      reason: 'a 44pt quote adds a 24px gap to every reply',
    );
  });

  testWidgets('the reply quote is pressable 44pt down, over the author line', (
    tester,
  ) async {
    await _pump(
      tester,
      Scaffold(
        body: _row(replyTo: message(content: 'the parent')),
      ),
      overrides: _resolved,
    );
    expectTouchTarget(
      tester,
      find.byKey(ReplyQuote.quoteKey),
      alignment: Alignment.topLeft,
    );
  });

  testWidgets('every profile colour swatch', (tester) async {
    await _pump(
      tester,
      const Scaffold(body: SingleChildScrollView(child: ProfileColourField())),
      overrides: [meProvider.overrideWith((ref) => Completer<api.Me>().future)],
    );
    final swatches = find.byWidgetPredicate((w) => w is SwatchTile);
    final count = AppCanvasColors.cursors.length + 1;
    expect(swatches, findsNWidgets(count));
    for (var i = 0; i < count; i++) {
      expectTouchTarget(tester, swatches.at(i), reason: 'swatch $i');
    }
  });

  for (final creating in const [false, true]) {
    testWidgets('sign-in alternatives, creating an account: $creating', (
      tester,
    ) async {
      await _pump(
        tester,
        Scaffold(
          body: SignInAlternatives(
            creatingAccount: creating,
            busy: false,
            onToggleCreating: () {},
            onUseDifferentSpace: () {},
          ),
        ),
      );
      final buttons = find.byType(AppButton);
      expect(buttons, findsNWidgets(2));
      expectTouchTarget(tester, buttons.first);
      expectTouchTarget(tester, buttons.last);
    });
  }

  testWidgets('a settings select row such as the microphone picker', (
    tester,
  ) async {
    await _pump(
      tester,
      Scaffold(
        body: SettingsSelectRow<String>(
          label: 'Microphone',
          value: 'a',
          choices: const [SettingsChoice(value: 'a', label: 'System default')],
          onChanged: (_) {},
        ),
      ),
    );
    expectTouchTarget(tester, find.byType(AppListRow));
  });
}
