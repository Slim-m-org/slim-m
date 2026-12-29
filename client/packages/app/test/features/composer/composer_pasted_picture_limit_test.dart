// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A picture over the server's limit is refused by name and number however it
/// gets in; a pasted one is no exception, and is not uploaded first.
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_attachments.dart';
import 'package:slimm_api/api.dart' as api;

import 'composer_harness.dart';

void main() {
  late AttachmentStagingController staging;
  late int uploads;

  setUp(() {
    uploads = 0;
    staging = AttachmentStagingController(
      maxBytes: () async => (bytes: 100, trial: false),
      // The real answer to a file over the limit: 413, ApiError::PayloadTooLarge.
      upload: (_, _, _) async {
        uploads++;
        throw const api.ServerException(
          'request body exceeds the size limit',
          413,
        );
      },
    );
    addTearDown(staging.dispose);
  });

  test('control: a picked picture over the limit is refused', () async {
    await staging.stageFile(MemoryFile('p.png', Uint8List(200)).source);
    await pumpEventQueue();
    expect(staging.refusal, contains('100 B'));
    expect(uploads, 0);
  });

  test('a pasted picture over the limit is refused the same way', () async {
    await staging.stage(Uint8List(200), 'pasted.png');
    await pumpEventQueue();
    expect(uploads, 0, reason: 'it was sent although it can only be refused');
    expect(staging.refusal, contains('100 B'));
  });
}
