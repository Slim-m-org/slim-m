// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The card by keyboard, and what stays put while an activity comes and goes.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/providers/presence_activity.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/profile_card_people.dart';

/// The nearest labelled button around whatever holds focus.
String _focused(WidgetTester tester) {
  var label = '';
  final context = FocusManager.instance.primaryFocus?.context;
  context?.visitAncestorElements((element) {
    final widget = element.widget;
    if (widget is! Semantics) return true;
    label = widget.properties.label ?? '';
    return label.isEmpty;
  });
  return label;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<ProviderContainer> _open(
  WidgetTester tester, {
  required Size size,
  double anchorTop = 0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final person = cardPeople['other']!;
  final container = ProviderContainer(
    overrides: person.overrides(await cardArt(tester)),
  );
  addTearDown(container.dispose);
  const anchor = Key('anchor');
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: Padding(
            padding: EdgeInsets.only(top: anchorTop),
            child: const SizedBox(key: anchor, width: 40, height: 40),
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
  unawaited(
    showMemberProfile(
      tester.element(find.byKey(anchor)),
      profile: person.profile,
    ),
  );
  await _settle(tester);
  return container;
}

/// From the picture at the card's top to the buttons at its foot.
Rect _card(WidgetTester tester) => tester
    .getRect(find.byKey(const Key('member-profile-avatar-slot')))
    .expandToInclude(tester.getRect(find.text('Message')));

void main() {
  const wide = Size(900, 1000);
  const phone = Size(390, 1400);

  testWidgets('Tab reaches More last, Enter opens it, Escape comes back', (
    tester,
  ) async {
    await _open(tester, size: wide);
    final order = <String>[];
    for (var i = 0; i < 20 && !order.contains('More for Juniper Vale'); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      order.add(_focused(tester));
    }
    expect(order.skip(order.indexOf('Message')), [
      'Message',
      'Call Juniper Vale',
      'Add note',
      'More for Juniper Vale',
    ], reason: '$order');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);
    expect(find.text('Block'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(_focused(tester), 'Notify me off hours');

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(find.text('Block'), findsNothing);
    expect(find.text('Message'), findsOneWidget, reason: 'the card stays');
    expect(_focused(tester), 'More for Juniper Vale');
  });

  for (final (name, size, anchorTop) in [
    ('popover', wide, 0.0),
    // Fits under its anchor until the activity comes.
    ('popover near the bottom', wide, 630.0),
    ('sheet', phone, 0.0),
  ]) {
    testWidgets('$name: an activity coming or going moves nothing abruptly', (
      tester,
    ) async {
      final container = await _open(tester, size: size, anchorTop: anchorTop);
      final sheet = size == phone;
      final before = _card(tester);

      Future<void> follow(void Function() change) async {
        var last = _card(tester);
        change();
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          final now = _card(tester);
          expect((now.top - last.top).abs(), lessThan(45));
          if (sheet) {
            expect(now.bottom, moreOrLessEquals(before.bottom));
          } else if (anchorTop == 0) {
            expect(now.top, moreOrLessEquals(before.top));
          }
          last = now;
        }
      }

      await follow(() => cardPeople['other']!.seed(container));
      expect(_card(tester).height, greaterThan(before.height + 40));
      expect(_card(tester).bottom, lessThanOrEqualTo(size.height));
      await follow(
        () => container.read(presenceActivityProvider.notifier).clear(),
      );
      expect(_card(tester), rectMoreOrLessEquals(before));
    });
  }
}
