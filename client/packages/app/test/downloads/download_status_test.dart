// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A download says how much has arrived, how fast and how long is left, can be
/// stopped from its chip or from the card that follows the user to any
/// channel, and once saved offers Open and Show in folder.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode;
import 'package:slimm_app/src/downloads/download_failures.dart';
import 'package:slimm_app/src/downloads/download_open.dart';
import 'package:slimm_app/src/downloads/download_target.dart';
import 'package:slimm_app/src/downloads/downloads_controller.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_chip.dart';
import 'package:slimm_app/src/widgets/transfer_meter.dart';
import 'package:slimm_design_system/design_system.dart';

import '../downloads_harness.dart';

class _PathedTarget extends FakeTarget implements PathedDownloadTarget {
  _PathedTarget(this.savedPath);

  @override
  final String savedPath;
}

const _iso = api.Attachment(
  id: 'iso1',
  filename: 'Win11.iso',
  contentType: 'application/octet-stream',
  size: 100,
);

class _Clock {
  DateTime now = DateTime(2026, 12, 17, 12);
}

void main() {
  group('formatDownloadLine', () {
    test('says amount of total from the first byte, before any estimate', () {
      expect(
        formatDownloadLine(
          received: 1024 * 1024,
          total: 4 * 1024 * 1024,
          meter: null,
        ),
        '1 MB of 4 MB',
      );
    });

    test('adds speed and time left once the meter has measured', () {
      final clock = _Clock();
      final meter = TransferMeter(() => clock.now)..record(0);
      for (var i = 1; i <= 4; i++) {
        clock.now = clock.now.add(const Duration(seconds: 1));
        meter.record(i * 10 * 1024 * 1024);
      }
      final line = formatDownloadLine(
        received: 40 * 1024 * 1024,
        total: 100 * 1024 * 1024,
        meter: meter,
      );
      expect(line, '40 MB of 100 MB · 10 MB/s · 6 s left');
    });

    test('with no length it shows what has been received', () {
      expect(
        formatDownloadLine(received: 2048, total: null, meter: null),
        '2 KB received',
      );
    });
  });

  group('safeToOpenSaved', () {
    test('a program is never opened from one tap', () {
      for (final name in [
        'a.exe',
        'B.MSI',
        'x.sh',
        'y.AppImage',
        'noext',
        'photo.pif',
        'setup.msix',
        'x.msc',
        'x.chm',
        'x.url',
        'x.application',
        'x.flatpakref',
        'x.unheardof',
        'macro.docm',
        'old.doc',
        'old.xls',
        'old.ppt',
        'page.html',
      ]) {
        expect(
          safeToOpenSaved('/home/u/Downloads/$name'),
          isFalse,
          reason: name,
        );
      }
      expect(safeToOpenSaved(r'C:\Users\u\Downloads\movie.mp4'), isTrue);
      expect(safeToOpenSaved('/home/u/Downloads/report.pdf'), isTrue);
      expect(safeToOpenSaved('/home/u/Downloads/a.docx'), isTrue);
    });

    test('the folder is the path without its file name', () {
      expect(folderOf('/home/u/Downloads/a.pdf'), '/home/u/Downloads');
      expect(folderOf(r'C:\Users\u\a.pdf'), r'C:\Users\u');
    });
  });

  group('on screen', () {
    late FakeAttachmentServer server;
    late FakeSaveDialog dialog;
    late ProviderContainer container;
    final opened = <Uri>[];

    Future<void> pumpApp(
      WidgetTester tester, {
      int? length = 100,
      api.Attachment attachment = _iso,
    }) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      opened.clear();
      server = FakeAttachmentServer(contentLength: length);
      dialog = FakeSaveDialog();
      container = ProviderContainer(
        overrides: [
          sessionProvider.overrideWithValue(
            api.SessionStore(tokens: testTokens),
          ),
          apiProvider.overrideWithValue(server.client()),
          downloadTargetOpenerProvider.overrideWithValue(dialog.call),
          savedFileLauncherProvider.overrideWithValue((
            url, {
            mode = LaunchMode.platformDefault,
          }) async {
            opened.add(url);
            return true;
          }),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            home: Scaffold(
              body: DownloadFailureHost(
                child: Center(child: AttachmentChip(attachment: attachment)),
              ),
            ),
          ),
        ),
      );
    }

    Future<void> settle(WidgetTester tester) =>
        tester.pump(const Duration(milliseconds: 200));

    testWidgets('the chip shows amount, and a card elsewhere lists it', (
      tester,
    ) async {
      await pumpApp(tester);
      await tester.tap(find.text('Win11.iso'));
      await settle(tester);
      server.body.add(List.filled(40, 0));
      await settle(tester);

      expect(find.text('40 B of 100 B'), findsNWidgets(2));
      expect(find.byTooltip('Cancel download'), findsNWidgets(2));
      unawaited(server.body.close());
      await settle(tester);
      await tester.pump(const Duration(seconds: 31));
    });

    testWidgets('Cancel stops the download and clears it', (tester) async {
      await pumpApp(tester);
      await tester.tap(find.text('Win11.iso'));
      await settle(tester);
      server.body.add([1, 2]);
      await settle(tester);

      await tester.tap(find.byTooltip('Cancel download').first);
      await settle(tester);

      expect(container.read(downloadsProvider), isEmpty);
      expect(dialog.targets.single.discarded, isTrue);
      expect(find.byTooltip('Cancel download'), findsNothing);
    });

    testWidgets('no length from the server shows the amount received', (
      tester,
    ) async {
      await pumpApp(
        tester,
        length: null,
        attachment: const api.Attachment(
          id: 'x',
          filename: 'stream.bin',
          contentType: 'application/octet-stream',
          size: 0,
        ),
      );
      await tester.tap(find.text('stream.bin'));
      await settle(tester);
      server.body.add(List.filled(2048, 0));
      await settle(tester);

      expect(find.text('2 KB received'), findsNWidgets(2));
      unawaited(server.body.close());
      await settle(tester);
      await tester.pump(const Duration(seconds: 31));
    });

    testWidgets('a saved file offers Open and Show in folder', (tester) async {
      await pumpApp(tester);
      dialog.make = () => _PathedTarget('/home/u/Downloads/Win11.iso.pdf');
      await tester.tap(find.text('Win11.iso'));
      await settle(tester);
      server.body.add([1]);
      unawaited(server.body.close());
      await settle(tester);

      expect(find.text('Saved'), findsNWidgets(2));
      await tester.tap(find.text('Open').first);
      await tester.tap(find.text('Show in folder').first);
      await settle(tester);
      expect(opened, [
        Uri.file('/home/u/Downloads/Win11.iso.pdf'),
        Uri.directory('/home/u/Downloads'),
      ]);
      await tester.pump(const Duration(seconds: 31));
    });

    testWidgets('a saved program only offers Show in folder', (tester) async {
      await pumpApp(tester);
      dialog.make = () => _PathedTarget('/home/u/Downloads/setup.exe');
      await tester.tap(find.text('Win11.iso'));
      await settle(tester);
      server.body.add([1]);
      unawaited(server.body.close());
      await settle(tester);

      expect(find.text('Open'), findsNothing);
      expect(find.text('Show in folder'), findsWidgets);
      await tester.pump(const Duration(seconds: 31));
    });

    testWidgets('a saved row clears itself after a while', (tester) async {
      await pumpApp(tester);
      await tester.tap(find.text('Win11.iso'));
      await settle(tester);
      server.body.add([1]);
      unawaited(server.body.close());
      await settle(tester);
      expect(find.text('Saved'), findsWidgets);

      await tester.pump(const Duration(seconds: 31));
      expect(find.text('Saved'), findsNothing);
      expect(container.read(downloadsProvider), isEmpty);
    });

    testWidgets('on a phone nothing overflows', (tester) async {
      await pumpApp(tester);
      await tester.tap(find.text('Win11.iso'));
      await settle(tester);
      server.body.add([1]);
      await settle(tester);
      expect(tester.takeException(), isNull);
      unawaited(server.body.close());
      await settle(tester);
      await tester.pump(const Duration(seconds: 31));
    });
  });
}
