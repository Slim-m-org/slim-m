// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A file picked in one thread stages in that thread, whichever is docked when the picker closes.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/widgets/composer_attachment_actions.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_attachments.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_picker.dart';

import 'composer_harness.dart' show FakePlatformFile;

AttachmentStagingController _staging() => AttachmentStagingController(
  upload: (_, _, _) => Completer<api.Attachment>().future,
);

void main() {
  testWidgets('the pick lands where it began and survives the composer', (
    tester,
  ) async {
    final picked = Completer<List<PlatformFile>>();
    final first = _staging();
    final second = _staging();
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    var docked = first;
    var mounted = true;
    late ComposerAttachmentActions actions;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          attachmentBatchPickerProvider(
            AttachmentSource.fileBrowser,
          ).overrideWithValue(() => picked.future),
        ],
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) {
              actions = ComposerAttachmentActions(
                ref: ref,
                context: () => context,
                focus: FocusNode(),
                attachments: () => docked,
                setError: (_) {},
                isMounted: () => mounted,
              );
              return const SizedBox();
            },
          ),
        ),
      ),
    );

    final pick = actions.pickAttachment(AttachmentSource.fileBrowser);
    docked = second;
    mounted = false;
    picked.complete([FakePlatformFile('a.png', Uint8List(4))]);
    await tester.runAsync(() => pick);

    expect(first.items, hasLength(1));
    expect(second.items, isEmpty);
  });

  test(
    'a pick that lands after its staging was closed stages nothing',
    () async {
      final closed = _staging()..dispose();

      final refusal = await closed.stage(Uint8List(4), 'late.png');

      expect(refusal, isNull);
      expect(closed.items, isEmpty);
    },
  );
}
