// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/src/mic_capture_options.dart';

void main() {
  test('a browser microphone chosen by id keeps its filters', () {
    const options = MicCaptureOptions(noiseSuppression: false);
    final asked = options.copyWith(deviceId: 'headset').withBrowserFilters({
      'deviceId': {'exact': 'headset'},
    });
    expect(asked['noiseSuppression'], isFalse);
    expect(asked['echoCancellation'], isTrue);
    expect(asked['deviceId'], {'exact': 'headset'});
  });

  test('constraints that already name the filters are left alone', () {
    const listed = {'optional': <Object>[]};
    expect(const MicCaptureOptions().withBrowserFilters(listed), listed);
  });
}
