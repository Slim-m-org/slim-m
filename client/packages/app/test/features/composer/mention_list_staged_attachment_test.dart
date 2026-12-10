// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// With the keyboard up, the mention suggestions leave the text field in view,
/// also when a staged file grows the composer after they have opened: as the
/// strip on a phone, and as the list, which gives up rows, in a wider window.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/composer/widgets/composer_attachments.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete_strip.dart';
import 'package:slimm_app/src/features/composer/widgets/staged_attachment_tile.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart'
    show membersProvider;
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';
import '../../ui_snapshot_support.dart';

const _phone = Size(393, 852);

/// Past the compact width, and short enough that the list has to give up rows.
const _wide = Size(640, 680);
const _keyboard = 336.0;
const _dpr = 3.0;

enum _Staging { none, beforeList, afterList }

Future<({Rect list, Rect field, Rect? chip})> _open(
  WidgetTester tester, {
  required bool thread,
  required _Staging staging,
  required Size view,
}) async {
  tester.view.physicalSize = view * _dpr;
  tester.view.devicePixelRatio = _dpr;
  tester.view.viewInsets = const FakeViewPadding(bottom: _keyboard * _dpr);
  tester.view.viewPadding = const FakeViewPadding(
    top: 59 * _dpr,
    bottom: 34 * _dpr,
  );
  tester.view.padding = const FakeViewPadding(top: 59 * _dpr);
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
  final router = fixtureRouter('/channels/c-general');
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: fixture.container,
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: router,
        builder: appChromeBuilder,
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 350));
  if (thread) {
    unawaited(router.push('/thread/c-general'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }
  void stage() => fixture.container
      .read(attachmentStagingProvider('c-general'))
      .addResolved(
        const api.Attachment(
          id: 'aa11',
          filename: 'quarterly-report.pdf',
          contentType: 'application/pdf',
          size: 1234,
        ),
        Uint8List(0),
      );
  if (staging == _Staging.beforeList) {
    stage();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }
  final field = find.bySubtype<EditableText>().last;
  await tester.showKeyboard(field);
  await tester.enterText(field, '@t');
  await waitUntil(
    tester,
    () => fixture.container.read(membersProvider).hasValue,
    reason: 'the roster loads once @ asks for it',
  );
  await tester.pump();
  if (staging == _Staging.afterList) {
    stage();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }
  tester.takeException();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 100));
  final rects = (
    list: tester.getRect(find.bySubtype<ComposerSuggestions>().last),
    field: tester.getRect(field),
    chip: staging == _Staging.none
        ? null
        : tester.getRect(find.bySubtype<StagedAttachmentTile>().last),
  );
  expect(tester.takeException(), isNull, reason: 'no layout overflow');
  await teardownFixture(tester, fixture.container, fixture.db);
  return rects;
}

void main() {
  setUpAll(loadRealFonts);

  for (final view in [_phone, _wide]) {
    for (final thread in [true, false]) {
      for (final staging in _Staging.values) {
        testWidgets(
          '${thread ? 'a thread' : 'a channel'} ${view.width.round()} wide keeps '
          'the field in view, file staged: ${staging.name}',
          variant: TargetPlatformVariant.only(TargetPlatform.iOS),
          (tester) async {
            final r = await _open(
              tester,
              thread: thread,
              staging: staging,
              view: view,
            );
            expect(r.list.height, greaterThan(0), reason: 'suggestions open');
            expect(r.field.bottom, lessThanOrEqualTo(view.height - _keyboard));
            expect(r.list.bottom, lessThanOrEqualTo(r.field.top));
            if (r.chip != null) {
              expect(r.list.top, greaterThanOrEqualTo(r.chip!.bottom));
            }
          },
        );
      }
    }
  }
}
