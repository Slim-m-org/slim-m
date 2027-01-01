// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A new account's composer: it says what is held back before anything is sent,
/// keeps the typed text, and lifts itself when the time is up. PNGs are written
/// only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_support.dart';
import 'composer_harness.dart';

api.Me _me(int? secondsLeft) => api.Me(
  id: 'self',
  username: 'newcomer',
  displayName: 'Newcomer',
  createdAt: 0,
  permissions: 0,
  newAccountSecondsLeft: secondsLeft,
);

const _held = 'New accounts can\'t send links or files until ';

Future<TextEditingController> _pump(
  WidgetTester tester, {
  required List<int?> secondsLeft,
  TargetPlatform platform = TargetPlatform.linux,
  Brightness brightness = Brightness.light,
  Size size = const Size(1000, 700),
  Sends? sends,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final controller = TextEditingController();
  addTearDown(controller.dispose);
  var fetches = 0;
  await tester.pumpWidget(
    composerHarness(
      controller: controller,
      sends: sends ?? Sends(),
      platform: platform,
      brightness: brightness,
      extraOverrides: [
        meProvider.overrideWith(
          (ref) async => _me(
            secondsLeft[fetches < secondsLeft.length
                ? fetches++
                : secondsLeft.length - 1],
          ),
        ),
      ],
    ),
  );
  await tester.pump();
  await tester.pump();
  return controller;
}

Future<void> _type(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(const Key('composer-field')), text);
  await tester.pump(const Duration(milliseconds: 400));
}

bool _canSend(WidgetTester tester) =>
    tester.widget<AppIconButton>(sendButton).onPressed != null;

void main() {
  setUpAll(loadRealFonts);

  testWidgets('says what is held back before anything is typed', (
    tester,
  ) async {
    await _pump(tester, secondsLeft: [3600 * 20]);
    expect(find.textContaining(_held), findsOneWidget);
  });

  testWidgets('an account that is not limited sees no line', (tester) async {
    await _pump(tester, secondsLeft: [null]);
    expect(find.textContaining('New accounts'), findsNothing);
  });

  testWidgets('a link holds the send and keeps the text', (tester) async {
    final sends = Sends();
    final controller = await _pump(
      tester,
      secondsLeft: [3600 * 20],
      sends: sends,
    );
    await _type(tester, 'see https://example.com');

    expect(find.textContaining('Take the link out to send.'), findsOneWidget);
    expect(_canSend(tester), isFalse);
    expect(controller.text, 'see https://example.com');

    await _type(tester, 'see you there');
    expect(_canSend(tester), isTrue);
  });

  testWidgets('a link inside code holds nothing', (tester) async {
    await _pump(tester, secondsLeft: [3600 * 20]);
    await _type(tester, 'run `curl https://example.com` first');
    expect(find.textContaining('Take the link out'), findsNothing);
    expect(_canSend(tester), isTrue);
  });

  testWidgets('mentioning everyone holds the send', (tester) async {
    await _pump(tester, secondsLeft: [3600 * 20]);
    await _type(tester, 'hi @everyone');
    expect(
      find.textContaining('Take the mention out to send.'),
      findsOneWidget,
    );
    expect(_canSend(tester), isFalse);
  });

  testWidgets('a refused file is said once, not under the standing line too', (
    tester,
  ) async {
    usePicker(pickedFile());
    await _pump(tester, secondsLeft: [3600 * 20]);
    await tester.tap(attachButton);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('New accounts'), findsOneWidget);
    await tester.pump(const Duration(seconds: 7));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('New accounts'), findsOneWidget);
    await tester.tap(find.text('Dismiss'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining(_held), findsOneWidget);
  });

  testWidgets('the attach button says why and opens no picker', (tester) async {
    final picker = usePicker(pickedFile());
    await _pump(tester, secondsLeft: [3600 * 20]);

    await tester.tap(attachButton);
    await tester.pump(const Duration(milliseconds: 400));

    expect(picker.calls, 0);
    expect(
      find.textContaining('New accounts can\'t send files or pictures until '),
      findsOneWidget,
    );
  });

  testWidgets('the line goes when the time is up', (tester) async {
    await _pump(tester, secondsLeft: [60, null]);
    expect(find.textContaining(_held), findsOneWidget);

    await tester.pump(const Duration(seconds: 61));
    await tester.pump();

    expect(find.textContaining(_held), findsNothing);
  });

  for (final (label, size, platform) in [
    ('desktop', const Size(1000, 420), TargetPlatform.linux),
    ('phone', const Size(390, 420), TargetPlatform.iOS),
  ]) {
    for (final brightness in Brightness.values) {
      testWidgets('new-account-composer-$label-${brightness.name}', (
        tester,
      ) async {
        await _pump(
          tester,
          secondsLeft: [3600 * 20],
          platform: platform,
          brightness: brightness,
          size: size,
        );
        await writeSnapshot(
          tester,
          'new-account-composer-$label-${brightness.name}',
        );
        await _type(tester, 'the map is at https://example.com/map');
        await writeSnapshot(
          tester,
          'new-account-link-$label-${brightness.name}',
        );
        expect(tester.takeException(), isNull);
      });
    }
  }
}
