// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A file that cannot be read says so wherever it came from: a picked and a
/// dropped one do, so a pasted and a shared one do too.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart' show DropItem, DropItemFile;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_attachment_drop_zone.dart';
import 'package:slimm_app/src/features/composer/providers/composer_attachment_drop.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_attachments.dart';
import 'package:slimm_app/src/features/share/providers/incoming_share.dart';
import 'package:slimm_app/src/features/share/widgets/channel_share_handoff.dart';
import 'package:slimm_api/api.dart' as api;

import 'composer_harness.dart';

/// A file whose disk went away between the choice and the read.
class _GoneFile extends DropItemFile {
  _GoneFile(super.path);

  @override
  Future<int> length() async =>
      throw const FileSystemException('Cannot open file');

  @override
  Future<Uint8List> readAsBytes() async =>
      throw const FileSystemException('Cannot open file');
}

void main() {
  late AttachmentStagingController staging;
  late ComposerAttachmentDropTarget target;

  setUp(() {
    staging = AttachmentStagingController(
      upload: (_, _, _) async => const api.Attachment(
        id: 'a',
        filename: 'a',
        contentType: 'x',
        size: 1,
      ),
    );
    addTearDown(staging.dispose);
    target = ComposerAttachmentDropTarget(staging: staging, setError: (_) {});
  });

  /// Runs [act] and hands back what escaped it unhandled.
  Future<List<Object>> escaping(FutureOr<void> Function() act) async {
    final escaped = <Object>[];
    await runZonedGuarded(() async {
      await act();
    }, (error, _) => escaped.add(error));
    await pumpEventQueue();
    return escaped;
  }

  test('control: a dropped file that cannot be read is named', () async {
    final escaped = await escaping(
      () => handleComposerDrop([_GoneFile('/gone/report.pdf')], target),
    );
    expect(escaped, isEmpty);
    expect(staging.refusal, contains('report.pdf'));
  });

  test('a shared file that cannot be read is named', () async {
    final escaped = <Object>[];
    try {
      await stageShare(
        target,
        const IncomingShare(
          files: [
            SharedFile(path: '/gone/report.pdf', name: 'report.pdf', length: 4),
          ],
        ),
      );
    } on FileSystemException catch (error) {
      escaped.add(error);
    }
    expect(escaped, isEmpty, reason: 'nothing catches it in the app either');
    expect(staging.refusal, contains('report.pdf'));
  });

  testWidgets('a pasted file that cannot be read is named', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    final paste = FakeClipboardPaste();
    await tester.pumpWidget(
      composerHarness(
        controller: controller,
        sends: Sends(),
        platform: TargetPlatform.linux,
        clipboardPaste: paste,
      ),
    );
    await tester.tap(
      find.byWidgetPredicate((w) => w is EditableText && !w.readOnly),
    );
    await tester.pump();
    final escaped = <Object>[];
    runZonedGuarded(
      () => paste.pasteFiles(<DropItem>[_GoneFile('/gone/report.pdf')]),
      (error, _) => escaped.add(error),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 4));
    expect(escaped, isEmpty, reason: 'nothing catches it in the app either');
    expect(find.textContaining('report.pdf'), findsOneWidget);
  });
}
