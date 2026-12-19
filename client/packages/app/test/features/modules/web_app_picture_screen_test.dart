// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A native web app page offers a picture (decision 0149): the app's own
/// prompt names the game and the file, and nothing saves without Save.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/providers/chrome_cover.dart';
import 'package:slimm_app/src/features/messages/widgets/image_export.dart';
import 'package:slimm_app/src/features/modules/providers/web_app_picture.dart';
import 'package:slimm_app/src/features/modules/widgets/web_app_save_sheet.dart';

import 'web_app_harness.dart';
import 'web_app_picture_test.dart' show onePixel;

class _Exporter implements ImageExporter {
  final saved = <String>[];
  bool dialogCancelled = false;

  @override
  bool get canShare => false;

  @override
  bool get savesToLibrary => false;

  @override
  Future<void> share(
    Uint8List bytes, {
    required String filename,
    required String contentType,
    Rect? origin,
  }) async {}

  @override
  Future<bool> save(Uint8List bytes, {required String filename}) async {
    if (dialogCancelled) return false;
    saved.add(filename);
    return true;
  }
}

String _offer({String name = '../Inkwell collage'}) => jsonEncode({
  'type': webAppSavePictureMessage,
  'name': name,
  'png': onePixel,
});

void main() {
  Future<(WebAppRig, _Exporter)> open(WidgetTester tester) async {
    final exporter = _Exporter();
    final rig = WebAppRig(
      extra: [imageExporterProvider.overrideWithValue(exporter)],
    );
    await rig.pump(tester);
    await rig.openPage(tester);
    return (rig, exporter);
  }

  List<Map<String, Object?>> replies(WebAppRig rig) => [
    for (final text in rig.host.posted)
      (jsonDecode(text) as Map).cast<String, Object?>(),
  ];

  webAppTest('the prompt names the game and file, and nothing saves yet', (
    tester,
  ) async {
    final (rig, exporter) = await open(tester);
    rig.host.say(_offer());
    await settle(tester);
    expect(find.text('Save this picture?'), findsOneWidget);
    expect(
      find.text('Low Poly Arena wants to save Inkwell collage.png.'),
      findsOneWidget,
    );
    expect(find.byKey(saveSheetPreviewKey), findsOneWidget);
    expect(exporter.saved, isEmpty);
    expect(replies(rig).map((r) => r['result']), ['asking']);
    expect(rig.container.read(pageCoversProvider), 1);
    expect(rig.host.calls, contains('visible false'));
  });

  webAppTest('Cancel answers cancelled and writes nothing', (tester) async {
    final (rig, exporter) = await open(tester);
    rig.host.say(_offer());
    await settle(tester);
    await tester.tap(find.byKey(saveSheetCancelKey));
    await settle(tester);
    expect(exporter.saved, isEmpty);
    expect(replies(rig).map((r) => r['result']), ['asking', 'cancelled']);
    expect(rig.container.read(pageCoversProvider), 0);
    expect(find.text('Save this picture?'), findsNothing);
  });

  webAppTest('Save writes once under the clean name and answers saved', (
    tester,
  ) async {
    final (rig, exporter) = await open(tester);
    rig.host.say(_offer());
    await settle(tester);
    await tester.tap(find.byKey(saveSheetSaveKey));
    await settle(tester);
    expect(exporter.saved, ['Inkwell collage.png']);
    expect(replies(rig).map((r) => r['result']), ['asking', 'saved']);
  });

  webAppTest('a cancelled save dialog answers cancelled', (tester) async {
    final (rig, exporter) = await open(tester);
    exporter.dialogCancelled = true;
    rig.host.say(_offer());
    await settle(tester);
    await tester.tap(find.byKey(saveSheetSaveKey));
    await settle(tester);
    expect(exporter.saved, isEmpty);
    expect(replies(rig).last['result'], 'cancelled');
  });

  webAppTest('a second offer while the prompt is open is ignored', (
    tester,
  ) async {
    final (rig, exporter) = await open(tester);
    rig.host.say(_offer());
    await settle(tester);
    rig.host.say(_offer(name: 'second'));
    await settle(tester);
    expect(find.text('Save this picture?'), findsOneWidget);
    await tester.tap(find.byKey(saveSheetSaveKey));
    await settle(tester);
    expect(exporter.saved, ['Inkwell collage.png']);
    expect(replies(rig), hasLength(2));
  });

  webAppTest('closing the screen under an open prompt cancels it', (
    tester,
  ) async {
    final (rig, exporter) = await open(tester);
    rig.host.say(_offer());
    await settle(tester);
    expect(find.text('Save this picture?'), findsOneWidget);
    rig.router.go('/');
    await settle(tester);
    expect(find.text('Save this picture?'), findsNothing);
    expect(exporter.saved, isEmpty);
  });

  webAppTest('a bad picture is answered unavailable with no prompt', (
    tester,
  ) async {
    final (rig, exporter) = await open(tester);
    rig.host.say(
      jsonEncode({
        'type': webAppSavePictureMessage,
        'name': 'x',
        'png': 'AAAA',
      }),
    );
    rig.host.say('not json');
    await settle(tester);
    expect(find.text('Save this picture?'), findsNothing);
    expect(exporter.saved, isEmpty);
    expect(replies(rig).map((r) => r['result']), ['unavailable']);
  });

  webAppTest('the prompt is a centered dialog wide, a full sheet narrow', (
    tester,
  ) async {
    final (rig, _) = await open(tester);
    rig.host.say(_offer());
    await settle(tester);
    expect(tester.getRect(find.byKey(saveSheetSaveKey)).right, lessThan(700));
    await tester.tap(find.byKey(saveSheetCancelKey));
    await settle(tester);
    tester.view.physicalSize = const Size(400, 800);
    rig.host.say(_offer());
    await settle(tester);
    expect(
      tester.getRect(find.byKey(saveSheetSaveKey)).right,
      greaterThan(340),
    );
    expect(tester.getRect(find.byKey(saveSheetCancelKey)).left, lessThan(60));
  });
}
