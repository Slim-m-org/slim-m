// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A picture pasted while the file limit is still being asked for belongs to the message Send is pressed on.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/composer/widgets/attachment_limit.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_attachments.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_send_gate.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_text_stats.dart';

void main() {
  test('a send right after a paste waits for the picture', () async {
    final limit = Completer<AttachmentLimit?>();
    final staging = AttachmentStagingController(
      maxBytes: () => limit.future,
      upload: (_, _, _) => Completer<Never>().future,
    );
    addTearDown(staging.dispose);
    unawaited(staging.stage(Uint8List(20), 'pasted.png'));
    await pumpEventQueue();
    final gate = ComposerSendGate(
      commandRunning: false,
      stats: ComposerTextStats.of('look at this'),
      attachments: staging,
      slowModeRemaining: 0,
    );
    expect(
      gate.canSend,
      isFalse,
      reason: 'the text goes out alone and the picture stays behind',
    );
  });
}
