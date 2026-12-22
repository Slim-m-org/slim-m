// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The camera's move to VP8 never switches back on a camera the person turned off meanwhile.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/src/camera_codec_fallback.dart';

void main() {
  late List<String> log;
  late bool wanted;

  setUp(() {
    log = [];
    wanted = true;
  });

  Future<void> run({
    bool live = true,
    void Function()? duringUnpublish,
    void Function()? duringRepublish,
  }) =>
      fallBackCameraToVp8(
        wanted: () => wanted,
        live: () => live,
        unpublish: () async {
          log.add('unpublish');
          duringUnpublish?.call();
        },
        republish: () async {
          log.add('republish');
          duringRepublish?.call();
        },
        turnOff: () async => log.add('off'),
      );

  test('moves a live camera by unpublishing and publishing again', () async {
    await run();
    expect(log, ['unpublish', 'republish']);
  });

  test('a camera already off is left alone', () async {
    await run(live: false);
    expect(log, isEmpty);
  });

  test('a press during the unpublish leaves the camera off', () async {
    await run(duringUnpublish: () => wanted = false);
    expect(log, ['unpublish']);
  });

  test('a press while the new capture opens turns it off again', () async {
    await run(duringRepublish: () => wanted = false);
    expect(log, ['unpublish', 'republish', 'off']);
  });
}
