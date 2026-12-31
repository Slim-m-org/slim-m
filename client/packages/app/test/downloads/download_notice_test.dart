// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One download, one notice: what the card covers, how it takes long names and
/// several files, and when its lines leave.
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/downloads/download_target.dart';
import 'package:slimm_app/src/downloads/downloads_controller.dart';
import 'package:slimm_app/src/providers/toasts.dart';
import 'package:slimm_app/src/widgets/bottom_surface.dart';
import 'package:slimm_design_system/design_system.dart';

import '../downloads_harness.dart';
import '../support/toast_host.dart';

const _long = 'The Dropped Frames Complete Texture Pack Edition.zip';

api.Attachment _file(String id, String name) => api.Attachment(
  id: id,
  filename: name,
  contentType: 'application/octet-stream',
  size: 100,
);

class _PathedTarget extends FakeTarget implements PathedDownloadTarget {
  _PathedTarget(this.savedPath);

  @override
  final String savedPath;
}

void main() {
  late FakeAttachmentServer server;
  late FakeSaveDialog dialog;
  late ProviderContainer container;
  const card = ValueKey('downloads');
  const composer = Key('composer');

  Future<void> pumpApp(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    dialog = FakeSaveDialog();
    container = downloadsContainer(server, dialog);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          builder: toastHost,
          home: const Scaffold(
            body: Column(
              children: [
                Expanded(child: SizedBox.expand()),
                // The composer with a call strip over it.
                BottomSurface(
                  child: SizedBox(
                    key: composer,
                    width: double.infinity,
                    height: 120,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
  }

  /// The server hands every request after the first a new body.
  Future<void> save(
    WidgetTester tester,
    String id,
    String name, {
    bool finish = true,
  }) async {
    unawaited(
      container.read(downloadsProvider.notifier).start(_file(id, name)),
    );
    await settle(tester);
    server.body.add([1]);
    if (finish) unawaited(server.body.close());
    await settle(tester);
  }

  setUp(() => server = FakeAttachmentServer(contentLength: 100));

  for (final size in [const Size(320, 640), const Size(700, 520)]) {
    testWidgets('three long names fit ${size.width} and cover no composer', (
      tester,
    ) async {
      await pumpApp(tester, size);
      dialog.make = () => _PathedTarget('/home/u/Downloads/a.zip');
      for (var i = 0; i < 3; i++) {
        await save(tester, 'f$i', '$i $_long');
      }

      expect(tester.takeException(), isNull);
      final rect = tester.getRect(find.byKey(card));
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(size.width));
      expect(rect.overlaps(tester.getRect(find.byKey(composer))), isFalse);
      expect(find.text('Saved'), findsNWidgets(3));
      expect(find.textContaining('…'), findsNWidgets(3));
      expect(find.textContaining('.zip'), findsNWidgets(3));
      expect(container.read(toastsProvider), isEmpty);
      await tester.pump(const Duration(seconds: 31));
    });
  }

  testWidgets('a short name is not cut where there is room', (tester) async {
    await pumpApp(tester, const Size(1280, 800));
    await save(tester, 'a', 'Dropped.zip');
    expect(find.text('Dropped.zip'), findsOneWidget);
    await tester.pump(const Duration(seconds: 31));
  });

  testWidgets('a toast stacks beside the card, never over it', (tester) async {
    await pumpApp(tester, const Size(1280, 800));
    await save(tester, 'a', 'a.zip');
    container.read(toastsProvider.notifier).show('Copied.');
    await settle(tester);

    final toast = tester.getRect(find.text('Copied.'));
    expect(toast.overlaps(tester.getRect(find.byKey(card))), isFalse);
    await tester.pump(const Duration(seconds: 31));
  });

  testWidgets('a failure sits in the card beside a success', (tester) async {
    await pumpApp(tester, const Size(320, 640));
    await save(tester, 'a', 'good.zip');
    dialog.make = () => FakeTarget()..failWrite = true;
    await save(tester, 'b', 'bad.zip', finish: false);

    expect(tester.takeException(), isNull);
    final rect = tester.getRect(find.byKey(card));
    expect(find.text('Could not save bad.zip.'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Saved'), findsOneWidget);
    expect(rect.overlaps(tester.getRect(find.byKey(composer))), isFalse);
    await tester.pump(const Duration(seconds: 31));
    expect(find.text('Saved'), findsNothing);
    expect(find.text('Could not save bad.zip.'), findsOneWidget);
  });

  testWidgets('the pointer on a saved line keeps it', (tester) async {
    await pumpApp(tester, const Size(1280, 800));
    await save(tester, 'a', 'a.zip');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(find.text('Saved')));
    addTearDown(mouse.removePointer);

    await tester.pump(const Duration(seconds: 61));
    expect(find.text('Saved'), findsOneWidget);

    await mouse.moveTo(Offset.zero);
    await tester.pump(const Duration(seconds: 31));
    expect(find.text('Saved'), findsNothing);
  });

  testWidgets('a result is announced once', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpApp(tester, const Size(1280, 800));
    await save(tester, 'a', 'a.zip');

    expect(find.bySemanticsLabel('Saved a.zip'), findsOneWidget);
    await tester.pump(const Duration(seconds: 31));
    semantics.dispose();
  });
}
