// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Files pasted together are attached in the order they were pasted, as
/// picked and dropped ones are, however long each takes to read.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart' show DropItemFile;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_attachment_drop_zone.dart';
import 'package:slimm_app/src/features/composer/providers/composer_attachment_drop.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_attachments.dart';

import 'composer_harness.dart';

class _File extends DropItemFile {
  _File(String name, this._read) : super('/files/$name');

  final Future<void> _read;

  @override
  Future<int> length() async => 4;

  @override
  Future<Uint8List> readAsBytes() async {
    await _read;
    return Uint8List.fromList(name.codeUnits);
  }
}

void main() {
  /// The staged names after [add] took a slow file and then a quick one.
  Future<List<String>> staged(
    WidgetTester tester,
    void Function(
      List<_File> files,
      FakeClipboardPaste paste,
      ProviderContainer container,
    )
    add,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    final paste = FakeClipboardPaste();
    late ProviderContainer container;
    await tester.pumpWidget(
      composerHarness(
        controller: controller,
        sends: Sends(),
        platform: TargetPlatform.linux,
        clipboardPaste: paste,
        extra: Builder(
          builder: (context) {
            container = ProviderScope.containerOf(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await tester.tap(
      find.byWidgetPredicate((w) => w is EditableText && !w.readOnly),
    );
    await tester.pump(const Duration(seconds: 4));
    final slow = Completer<void>();
    add(
      [_File('1-slow.txt', slow.future), _File('2-quick.txt', Future.value())],
      paste,
      container,
    );
    await tester.pump(const Duration(seconds: 4));
    slow.complete();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    return [
      for (final a in container.read(attachmentStagingProvider('c1')).items)
        a.filename,
    ];
  }

  testWidgets('control: dropped files keep their order', (tester) async {
    final names = await staged(
      tester,
      (files, _, container) => unawaited(
        handleComposerDrop(
          files,
          container.read(composerAttachmentDropProvider('c1')),
        ),
      ),
    );
    expect(names, ['1-slow.txt', '2-quick.txt']);
  });

  testWidgets('pasted files keep their order', (tester) async {
    final names = await staged(
      tester,
      (files, paste, _) => paste.pasteFiles(files),
    );
    expect(names, ['1-slow.txt', '2-quick.txt']);
  });
}
