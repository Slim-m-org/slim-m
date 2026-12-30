// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The card's blocks start on one left edge with one gap between them, and a
/// finger target reaches into that gap without taking room there.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_app/src/features/members/widgets/activity_card.dart';
import 'package:slimm_app/src/features/members/widgets/member_card_parts.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_app/src/features/members/widgets/profile_banner.dart';
import 'package:slimm_app/src/features/members/widgets/user_avatar.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/profile_card_people.dart';
import '../../support/reduced_motion_harness.dart';
import '../../touch_hit_support.dart';

Future<void> _pump(
  WidgetTester tester,
  String who, {
  double width = 393,
  double textScale = 1,
  bool phone = true,
}) async {
  tester.view.physicalSize = Size(width, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final person = cardPeople[who]!;
  final container = ProviderContainer(
    overrides: person.overrides(await cardArt(tester)),
  );
  addTearDown(container.dispose);
  person.seed(container);
  final body = MemberProfileBody(
    profile: person.profile,
    compact: phone,
    onDone: () {},
  );
  await tester.pumpWidget(
    reducedMotionRouterApp(
      container: container,
      size: Size(width, 2400),
      router: GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => Scaffold(
              body: Align(alignment: Alignment.topLeft, child: body),
            ),
          ),
        ],
      ),
    ),
  );
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// The nearest drawn box around [text] or [icon]: a pill or a chip.
Finder _pill(Finder inside) => find
    .ancestor(
      of: inside,
      matching: find.byWidgetPredicate(
        (w) => w is Container && w.decoration != null,
      ),
    )
    .first;

final _activity = find.byWidgetPredicate(
  (w) => w is ActivityCard && w.activities.isNotEmpty,
);

final _rule = find.byWidgetPredicate(
  (w) => w is MemberCardRule && w.key == null,
);

const _discord = 'Juniper (junipervale)';

void main() {
  for (final (width, phone) in const [
    (320.0, true),
    (393.0, true),
    (430.0, true),
    (800.0, false),
  ]) {
    final name = phone ? 'the phone at $width' : 'the pointer card';

    testWidgets('$name: every block starts on one left edge', (tester) async {
      await _pump(tester, 'full', width: width, phone: phone);
      final edge =
          tester
              .getTopLeft(
                find.byWidgetPredicate(
                  (w) => w is ProfileBanner && w.colour != null,
                ),
              )
              .dx +
          AppSpacing.s16;
      final lefts = {
        'status': tester.getTopLeft(find.text('back after lunch')).dx,
        'join date': tester.getTopLeft(find.byIcon(AppIcons.calendar)).dx,
        'activity': tester.getTopLeft(_activity).dx,
        'voice chip': tester.getTopLeft(_pill(find.text('voice'))).dx,
        if (phone) 'roles heading': tester.getTopLeft(find.text('ROLES')).dx,
        'first role': tester.getTopLeft(_pill(find.text('Harbour crew'))).dx,
      };
      for (final MapEntry(key: block, value: left) in lefts.entries) {
        expect(left, moreOrLessEquals(edge), reason: block);
      }
    });

    testWidgets('$name: one gap between the blocks', (tester) async {
      await _pump(tester, 'full', width: width, phone: phone);
      final voice = tester.getRect(_pill(find.text('voice')));
      final discord = tester.getRect(_pill(find.text(_discord)));
      final chipsBottom = discord.bottom > voice.bottom
          ? discord.bottom
          : voice.bottom;
      final rolesTop = phone
          ? tester.getTopLeft(_pill(find.byIcon(AppIcons.add))).dy
          : tester.getTopLeft(_pill(find.text('Harbour crew'))).dy;
      final gaps = {
        'join date to activity':
            tester.getTopLeft(_activity).dy -
            tester.getBottomLeft(find.text('Joined Oct 2026')).dy,
        'activity to chips': voice.top - tester.getBottomLeft(_activity).dy,
        'chips to roles': rolesTop - chipsBottom,
        'roles to the rule':
            tester.getTopLeft(_rule).dy -
            tester.getBottomLeft(_pill(find.text('Tinkerers'))).dy,
      };
      for (final MapEntry(key: where, value: gap) in gaps.entries) {
        expect(
          gap,
          moreOrLessEquals(AppSpacing.s12, epsilon: 1),
          reason: where,
        );
      }
      if (discord.top > voice.bottom) {
        expect(
          discord.top - voice.bottom,
          // Inside the block, where a pointer needs less than a finger does.
          moreOrLessEquals(phone ? AppSpacing.s12 : AppSpacing.s8, epsilon: 1),
        );
      }
    });
  }

  testWidgets('the picture hangs half below the banner, the name under it', (
    tester,
  ) async {
    for (final phone in [true, false]) {
      await _pump(tester, 'full', width: phone ? 393 : 800, phone: phone);
      final banner = tester.getRect(
        find.byWidgetPredicate((w) => w is ProfileBanner && w.colour != null),
      );
      final picture = tester.getRect(
        find.byWidgetPredicate((w) => w is UserAvatar && w.presence),
      );
      expect(picture.center.dy, moreOrLessEquals(banner.bottom, epsilon: 1));
      expect(
        tester.getTopLeft(find.text('Juniper Vale')).dy - banner.bottom,
        greaterThanOrEqualTo(AppSpacing.s8),
      );
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a finger reaches 44 pt around the chips and the roles heading, '
      'and no two of them overlap', (tester) async {
    for (final width in [320.0, 393.0]) {
      await _pump(tester, 'full', width: width);
      final chip = find.ancestor(
        of: find.text('voice'),
        matching: find.byWidgetPredicate(
          (w) => w is FocusableTapTarget && w.onTap != null,
        ),
      );
      final account = find.ancestor(
        of: find.text(_discord),
        matching: find.byWidgetPredicate(
          (w) => w is InkWell && w.onTap != null,
        ),
      );
      final roles = find.bySemanticsLabel(RegExp('^Roles for '));
      for (final target in [chip, account, roles]) {
        expectTouchTarget(tester, target);
      }
      final targets = [chip, account, roles].map(tester.getRect).toList();
      for (var a = 0; a < targets.length; a++) {
        for (var b = a + 1; b < targets.length; b++) {
          final shared = targets[a].intersect(targets[b]);
          expect(
            shared.width > 0.5 && shared.height > 0.5,
            isFalse,
            reason: '$width: ${targets[a]} overlaps ${targets[b]}',
          );
        }
      }
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a long status takes three full lines, over the date', (
    tester,
  ) async {
    await _pump(tester, 'long', width: 320);
    final status = tester.getRect(find.textContaining('writing the last'));
    final date = tester.getRect(find.text('Joined Oct 2026'));
    final line = tester.getSize(find.text('@adabrook')).height;

    expect(status.width, greaterThan(320 - 2 * AppSpacing.s16 - 24));
    expect(status.height, greaterThan(line * 2.5));
    expect(date.top, greaterThanOrEqualTo(status.bottom));
  });

  for (final who in ['full', 'long', 'own', 'nothing', 'bot', 'deleted']) {
    testWidgets('$who: nothing overflows at 320 with 2x letters', (
      tester,
    ) async {
      await _pump(tester, who, width: 320, textScale: 2);

      expect(tester.takeException(), isNull);
    });
  }
}
