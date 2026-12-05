// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Content addressing gives the same file the same id, so staging it twice
/// would send one attachment id twice and the server refuses that.
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/widgets/composer_attachments.dart';

const _attachment = api.Attachment(
  id: 'same',
  filename: 'cat.png',
  contentType: 'image/png',
  size: 4,
);

void main() {
  final bytes = Uint8List.fromList([1, 2, 3, 4]);

  test('the same file picked twice stages one chip and says why', () async {
    final controller = AttachmentStagingController(
      upload: (_, _, _) async => _attachment,
    );
    await controller.stage(bytes, 'cat.png');
    await Future<void>.delayed(Duration.zero);
    await controller.stage(bytes, 'cat.png');
    await Future<void>.delayed(Duration.zero);

    expect(controller.items, hasLength(1));
    expect(controller.readyIds, ['same']);
    expect(controller.refusal, contains('already attached'));
  });

  test('a resolved attachment already staged is not added twice', () {
    final controller = AttachmentStagingController(
      upload: (_, _, _) async => _attachment,
    );
    expect(controller.addResolved(_attachment, bytes), isNull);
    expect(controller.addResolved(_attachment, bytes), contains('already'));
    expect(controller.items, hasLength(1));
  });
}
