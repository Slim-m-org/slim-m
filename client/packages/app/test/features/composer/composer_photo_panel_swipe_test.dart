// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The photo panel closes on a swipe down over the message box, even with its
/// grid scrolled partway, where a swipe on the photos only scrolls them.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/composer/widgets/photo_library.dart';
import 'package:slimm_app/src/features/composer/widgets/staged_attachment_model.dart';

import 'composer_harness.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

class _Roll implements PhotoLibrary {
  @override
  Future<PhotoAccess> requestAccess() async => PhotoAccess.full;

  @override
  Future<List<RecentPhoto>> recent(int n) async => [
    for (var i = 0; i < n && i < 50; i++) RecentPhoto('p$i'),
  ];

  @override
  Future<Uint8List?> thumbnail(String id, int pixels) async => _png;

  @override
  Future<FileSource?> original(String id) async => null;

  @override
  Future<void> clearCache() async {}

  @override
  Future<void> manageLimited() async {}
}

final _title = find.text('Recent photos');
final _field = find.bySemanticsLabel(RegExp('Message'));
final _grid = find.bySemanticsLabel('Attach photo');

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  late TextEditingController controller;
  setUp(() => controller = TextEditingController());
  tearDown(() => controller.dispose());

  Future<void> openScrolled(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      composerHarness(
        controller: controller,
        sends: Sends(),
        platform: TargetPlatform.iOS,
        extraOverrides: [photoLibraryProvider.overrideWithValue(_Roll())],
      ),
    );
    await tester.tap(moreActionsButton);
    await _settle(tester);
    await tester.tap(find.text('Photo library'));
    await _settle(tester);
    await tester.drag(_grid.at(4), const Offset(0, -500));
    await _settle(tester);
    expect(find.text('All photos'), findsNothing, reason: 'scrolled');
    expect(_title, findsOneWidget);
  }

  testWidgets('a swipe down on the message box closes it', (tester) async {
    await openScrolled(tester);

    await tester.drag(_field, const Offset(0, 120));
    await _settle(tester);

    expect(_title, findsNothing);
  });

  testWidgets('a nudge or an upward swipe on the message box does not', (
    tester,
  ) async {
    await openScrolled(tester);

    await tester.timedDrag(
      _field,
      const Offset(0, 24),
      const Duration(milliseconds: 600),
    );
    await _settle(tester);
    expect(_title, findsOneWidget);

    await tester.drag(_field, const Offset(0, -120));
    await _settle(tester);
    expect(_title, findsOneWidget);
  });
}
