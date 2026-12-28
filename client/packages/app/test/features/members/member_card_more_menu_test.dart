// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The card by keyboard, what stays put while an activity comes and goes, and
/// that every row behind More can be read and reached.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/presence_activity.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_app/src/features/settings/providers/notification_schedule_controller.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/member_card_menu.dart';
import '../../support/profile_card_people.dart';
import '../../ui_snapshot_support.dart';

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
  String who = 'other',
  double textScale = 1,
  bool allowedOffHours = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final person = cardPeople[who]!;
  final container = ProviderContainer(
    overrides: [
      ...person.overrides(await cardArt(tester)),
      notificationScheduleProvider.overrideWith(
        (ref) async => _schedule(allowedOffHours ? person.profile.id : null),
      ),
    ],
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

api.NotificationSchedule _schedule(String? allowed) => api.NotificationSchedule(
  timezone: 'UTC',
  days: const [],
  offHoursMode: api.OffHoursMode.values.first,
  snoozeUntil: null,
  allowedUserIds: [?allowed],
  allowedChannelIds: const [],
);

/// From the picture at the card's top to the buttons at its foot.
Rect _card(WidgetTester tester) => tester
    .getRect(find.byKey(const Key('member-profile-avatar-slot')))
    .expandToInclude(tester.getRect(find.text('Message')));

void main() {
  const wide = Size(900, 1000);
  const phone = Size(390, 1400);

  setUpAll(loadRealFonts);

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

  for (final (device, size) in [('desktop', wide), ('phone', phone)]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('$device at $scale: every row reads whole, in the window', (
        tester,
      ) async {
        for (final (who, allowed, labels) in [
          (
            'other',
            true,
            [
              'Stop off-hours notifications',
              'Moderate...',
              'Report user',
              'Block',
            ],
          ),
          ('other', false, ['Notify me off hours']),
          ('own', false, ['Edit about', 'Change nickname', 'Profile settings']),
        ]) {
          await tester.pumpWidget(const SizedBox());
          await _open(
            tester,
            size: size,
            who: who,
            textScale: scale,
            allowedOffHours: allowed,
          );
          await (who == 'own' ? openEditProfile : openCardMore)(tester);
          await _settle(tester);
          for (final label in labels) {
            final text = tester.renderObject<RenderParagraph>(find.text(label));
            expect(text.didExceedMaxLines, isFalse, reason: label);
            final box = tester.getRect(find.text(label));
            expect(box.left, greaterThanOrEqualTo(8), reason: label);
            expect(box.right, lessThanOrEqualTo(size.width), reason: label);
          }
        }
      });
    }
  }

  for (final (who, last) in [('other', 'Block'), ('own', 'Profile settings')]) {
    for (final still in [false, true]) {
      testWidgets('$who, reduced motion $still: opened rows come into view on '
          'a short phone', (tester) async {
        const short = Size(390, 420);
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            FakeAccessibilityFeatures(disableAnimations: still);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        await _open(tester, size: short, who: who);
        final open = find.bySemanticsLabel(
          who == 'own' ? 'Edit profile' : 'More for Juniper Vale',
        );
        await tester.ensureVisible(open);
        await _settle(tester);
        await tester.tap(open);
        await tester.pump();
        await tester.pump();
        if (!still) await _settle(tester);

        expect(
          tester.getRect(find.text(last)).bottom,
          lessThanOrEqualTo(short.height),
        );
        expect(find.text(last).hitTestable(), findsOneWidget);
      });
    }
  }
}
