// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// With the soft keyboard up in a short window, the mention list shrinks to
/// the room left instead of running down over the field it belongs to. The
/// window is just past the compact width, under which `@` is a strip instead.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/widgets/channel_header.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart'
    show membersProvider;
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';
import '../../ui_snapshot_support.dart';

Future<({Rect list, Rect field, double openHeight, double barBottom})>
_openMentions(
  WidgetTester tester, {
  required double keyboard,
  Size size = const Size(640, 600),
  double? riseTo,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  addTearDown(tester.view.reset);
  final fixture = await fixtureContainer(
    extraOverrides: [
      membersProvider.overrideWith(
        (ref) => [
          for (var i = 0; i < 12; i++)
            api.UserProfile(
              id: 'u$i',
              username: 'tester-$i',
              displayName: 'Tester $i',
              createdAt: 0,
            ),
        ],
      ),
    ],
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: fixture.container,
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: fixtureRouter('/channels/c-general'),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 350));
  final field = find.bySubtype<EditableText>().last;
  await tester.showKeyboard(field);
  await tester.enterText(field, '@');
  await waitUntil(
    tester,
    () => fixture.container.read(membersProvider).hasValue,
    reason: 'the roster loads once @ asks for it',
  );
  final openHeight = tester
      .getSize(find.bySubtype<ComposerAutocomplete>())
      .height;
  if (riseTo != null) {
    tester.view.viewInsets = FakeViewPadding(bottom: riseTo);
    await tester.pump();
    await tester.pump();
  }
  final rects = (
    list: tester.getRect(find.bySubtype<ComposerAutocomplete>()),
    field: tester.getRect(field),
    openHeight: openHeight,
    barBottom: tester.getRect(find.bySubtype<ChannelHeader>().first).bottom,
  );
  expect(tester.takeException(), isNull, reason: 'no layout overflow');
  await teardownFixture(tester, fixture.container, fixture.db);
  return rects;
}

void main() {
  setUpAll(loadRealFonts);

  testWidgets(
    'the list ends above the field and below the app bar when the keyboard leaves 270 px',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (tester) async {
      final r = await _openMentions(tester, keyboard: 330);
      expect(r.list.bottom, lessThanOrEqualTo(r.field.top));
      expect(
        r.list.top,
        greaterThanOrEqualTo(r.barBottom),
        reason: 'clear of the channel header',
      );
      expect(r.list.height, lessThan(AppSizes.controlMd * 7));
    },
  );

  testWidgets(
    'without a keyboard the list keeps its full eight rows',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (tester) async {
      final r = await _openMentions(tester, keyboard: 0);
      expect(r.list.height, greaterThan(AppSizes.controlMd * 7));
      expect(r.list.bottom, lessThanOrEqualTo(r.field.top));
    },
  );

  testWidgets(
    'a keyboard that rises after the list opened shrinks it',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (tester) async {
      final r = await _openMentions(tester, keyboard: 0, riseTo: 330);
      expect(r.list.height, lessThan(r.openHeight));
      expect(r.list.bottom, lessThanOrEqualTo(r.field.top));
      expect(r.list.top, greaterThanOrEqualTo(r.barBottom));
    },
  );

  testWidgets(
    'a landscape tablet with a tall keyboard still gets at least three rows',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (tester) async {
      final r = await _openMentions(
        tester,
        keyboard: 400,
        size: const Size(1024, 768),
      );
      expect(r.list.height, greaterThanOrEqualTo(AppSizes.controlMd * 3));
      expect(r.list.bottom, lessThanOrEqualTo(r.field.top));
    },
  );
}
