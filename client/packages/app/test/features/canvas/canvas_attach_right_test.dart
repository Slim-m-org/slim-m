// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Without the right to send files the board offers no picture of its own:
/// not "Add image from file", not a picture or GIF stamp. Emoji stamps stay.
library;

import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/widgets/stamp_picker.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/widgets/app_drop_zone.dart';

import 'canvas_pane_harness.dart';

const _draws = Perm.viewChannel | Perm.sendMessages | Perm.useCanvas;

void main() {
  testWidgets('a picture dropped without the right is refused, not uploaded', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fixture = CanvasPaneFixture(channelPermissions: _draws);
    final container = fixture.container();
    addTearDown(container.dispose);
    addTearDown(fixture.events.close);
    await pumpCanvasPane(tester, container, tool: null);
    await tester.pump(const Duration(milliseconds: 500));

    final zone = tester.widget<AppDropZone>(
      find.byWidgetPredicate((w) => w is AppDropZone && w.enabled),
    );
    zone.onDrop([
      DropItemFile.fromData(canvasPngFixture, path: 'a.png'),
    ], Offset.zero);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text(noFilesHereNotice), findsOneWidget);
    expect(fixture.posted, isEmpty);
  });

  for (final (name, size) in [
    ('desktop', const Size(1280, 800)),
    ('phone', const Size(390, 800)),
  ]) {
    for (final (bits, offered) in [
      (_draws, false),
      (_draws | Perm.attachFiles, true),
      // The server asks no Send messages of a canvas picture.
      (Perm.viewChannel | Perm.useCanvas | Perm.attachFiles, true),
    ]) {
      testWidgets('$name: pictures are offered: $offered, bits $bits', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final fixture = CanvasPaneFixture(channelPermissions: bits);
        final container = fixture.container();
        addTearDown(container.dispose);
        addTearDown(fixture.events.close);
        await pumpCanvasPane(tester, container, tool: null);
        await tester.pump(const Duration(milliseconds: 500));

        await tester.tap(find.bySemanticsLabel('More canvas actions'));
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          find.text('Add image from file'),
          offered ? findsOneWidget : findsNothing,
        );
        await tester.tapAt(const Offset(4, 4));
        await tester.pump(const Duration(milliseconds: 500));

        final pane = tester.element(find.byTooltip('More canvas actions'));
        unawaited(showStampPicker(pane, channelId: 'c1', onPicked: (_) {}));
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Picture'), offered ? findsOneWidget : findsNothing);
      });
    }
  }

  testWidgets('a dropped picture names its channel to the upload', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fixture = CanvasPaneFixture(
      channelPermissions: Perm.viewChannel | Perm.useCanvas | Perm.attachFiles,
    );
    final container = fixture.container();
    addTearDown(container.dispose);
    addTearDown(fixture.events.close);
    await pumpCanvasPane(tester, container, tool: null);
    await tester.pump(const Duration(milliseconds: 500));

    final zone = tester.widget<AppDropZone>(
      find.byWidgetPredicate((w) => w is AppDropZone && w.enabled),
    );
    zone.onDrop([
      DropItemFile.fromData(canvasPngFixture, path: 'a.png'),
    ], Offset.zero);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump(const Duration(milliseconds: 500));

    expect(fixture.attachmentUploadChannels, ['c1']);
  });
}
