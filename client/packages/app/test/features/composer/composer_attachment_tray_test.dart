// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A burst of pasted files never pushes the composer off screen: the tray
/// stops at the files one message carries, scrolls past a few rows, and says
/// why Send is waiting only when a file failed, with one control to clear them.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/widgets/composer_attachments.dart'
    show kMaxStagedAttachments;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/async_wait.dart';
import 'composer_harness.dart';

final _bytes = Uint8List.fromList([1, 2, 3, 4]);

/// Every upload is refused by the rate limit, as a tester's burst of 14 was.
api.SlimmApi _rateLimitedApi(Ref ref) => testApi(
  (request) async => http.Response(
    jsonEncode({'error': 'slow down'}),
    429,
    headers: {'content-type': 'application/json', 'retry-after': '30'},
  ),
  session: ref.watch(sessionProvider),
);

/// Every upload hangs, so a staged file stays uploading for the whole test.
api.SlimmApi _hangingApi(Ref ref) => testApi(
  // The emoji list is answered, or each try for it would leave a deadline of its own.
  (request) => request.url.path == '/emoji'
      ? Future.value(http.Response('[]', 200))
      : Completer<http.Response>().future,
  session: ref.watch(sessionProvider),
);

void main() {
  late TextEditingController controller;
  late FakeClipboardPaste paste;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    controller = TextEditingController();
    paste = FakeClipboardPaste();
  });

  tearDown(() => controller.dispose());

  Future<void> pumpPhone(
    WidgetTester tester, {
    api.SlimmApi Function(Ref) apiBuilder = _rateLimitedApi,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      composerHarness(
        controller: controller,
        sends: Sends(),
        platform: TargetPlatform.linux,
        clipboardPaste: paste,
        apiBuilder: apiBuilder,
      ),
    );
    await tester.tap(find.byKey(const Key('composer-action-bar')));
    await tester.pump();
  }

  Future<void> pasteMany(WidgetTester tester, int count) async {
    for (var i = 0; i < count; i++) {
      paste.paste(_bytes, 'shot-$i.png');
      await tester.pump();
    }
    await pumpFrames(tester);
  }

  testWidgets('a file past the per-message limit is refused, in words', (
    tester,
  ) async {
    await pumpPhone(tester);
    await pasteMany(tester, kMaxStagedAttachments + 2);

    expect(find.text('shot-${kMaxStagedAttachments - 1}.png'), findsOneWidget);
    expect(find.text('shot-$kMaxStagedAttachments.png'), findsNothing);
    expect(
      find.textContaining('one message holds up to $kMaxStagedAttachments'),
      findsOneWidget,
    );
  });

  testWidgets('a full tray scrolls and leaves the field on screen', (
    tester,
  ) async {
    await pumpPhone(tester);
    await pasteMany(tester, kMaxStagedAttachments);

    final tray = tester.getRect(
      find.byKey(const Key('composer-attachment-tray')),
    );
    expect(tray.height, lessThanOrEqualTo(844 * 0.25));
    final bar = tester.getRect(find.byKey(const Key('composer-action-bar')));
    expect(bar.top, greaterThan(844 / 2));
    expect(bar.bottom, lessThanOrEqualTo(844));
  });

  testWidgets('failed files say why Send waits, and clear in one tap', (
    tester,
  ) async {
    await pumpPhone(tester);
    await pasteMany(tester, 3);

    expect(
      find.text('3 files did not upload. Retry or remove them to send.'),
      findsOneWidget,
    );
    expect(tester.widget<AppIconButton>(sendButton).onPressed, isNull);

    await tester.tap(find.text('Remove failed'));
    await pumpFrames(tester);

    expect(find.textContaining('did not upload'), findsNothing);
    expect(find.text('shot-0.png'), findsNothing);
  });

  testWidgets('a running upload shows its tile and no line under the tray', (
    tester,
  ) async {
    await pumpPhone(tester, apiBuilder: _hangingApi);
    await pasteMany(tester, 1);
    // The size limit is asked first and given up on after three seconds.
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(find.text('shot-0.png'), findsOneWidget);
    expect(find.textContaining('Send waits'), findsNothing);
    expect(find.textContaining('Keep slim-m open'), findsNothing);
    expect(tester.widget<AppIconButton>(sendButton).onPressed, isNull);

    // Let the hung request reach its deadline so no timer outlives the test.
    await tester.pump(const Duration(seconds: 46));
  });
}
