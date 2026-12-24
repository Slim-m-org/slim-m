// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The row's short value keeps the part of a device name that tells it apart.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/widgets/call_device_options.dart';
import 'package:slimm_rtc/rtc.dart';

const _sonar = 'SteelSeries Sonar Virtual Audio Device';

AudioDevice _device(String id, String label) =>
    AudioDevice(id: id, label: label);

void main() {
  test('a driver named after the device is left out of the value', () {
    final devices = [
      _device('a', 'SteelSeries Sonar - Chat ($_sonar)'),
      _device('b', 'SteelSeries Sonar - Gaming ($_sonar)'),
    ];
    expect(audioDeviceValue(devices, 'b'), 'SteelSeries Sonar - Gaming');
  });

  test('the driver stays when it is all that tells two apart', () {
    final devices = [
      _device('a', 'Microphone (USB Audio)'),
      _device('b', 'Microphone (Realtek Audio)'),
    ];
    expect(audioDeviceValue(devices, 'b'), 'Microphone (Realtek Audio)');
  });

  test(
    'a maker no other device shares stays, for it is the name people know',
    () {
      final devices = [
        _device('a', 'Microphone (Blue Yeti)'),
        _device('b', 'Stereo Mix (Realtek(R) Audio)'),
        _device('c', 'Line In (Realtek(R) Audio)'),
      ];
      expect(audioDeviceValue(devices, 'a'), 'Microphone (Blue Yeti)');
      expect(audioDeviceValue(devices, 'c'), 'Line In');
    },
  );
}
