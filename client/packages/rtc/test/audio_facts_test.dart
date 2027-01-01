// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/src/audio_facts.dart';
import 'package:slimm_rtc/src/audio_facts_parse.dart';
import 'package:slimm_rtc/src/audio_facts_reader.dart';

/// Recorded from `pactl -f json list sources` (PipeWire 1.6, pactl 17).
const _sources = '''
[{"name":"spk.monitor","description":"Monitor of spk","monitor_source":"spk",
  "sample_specification":"float32le 2ch 48000Hz",
  "properties":{"device.class":"monitor"}},
 {"name":"alsa_input.usb-Blue_Yeti","description":"Yeti Stereo Microphone",
  "monitor_source":"","sample_specification":"float32le 2ch 48000Hz",
  "properties":{"device.bus":"usb"}},
 {"name":"bluez_input.AA_BB.0","description":"Anna's AirPods Pro",
  "monitor_source":"","sample_specification":"float32le 1ch 16000Hz",
  "properties":{"device.api":"bluez5","device.bus":"bluetooth",
    "api.bluez5.profile":"headset-head-unit","device.form_factor":"headset"}},
 {"name":"alsa_input.pci-0000","description":"Built-in Audio Analog Stereo",
  "monitor_source":"","sample_specification":"float32le 2ch 44100Hz",
  "properties":{"device.bus":"pci","device.form_factor":"internal"}}]''';

/// A sink names its own monitor in `monitor_source`.
const _sinks = '''
[{"name":"spk","description":"Speakers","monitor_source":"spk.monitor",
  "sample_specification":"float32le 2ch 48000Hz",
  "properties":{"device.bus":"usb"}}]''';

/// WirePlumber's stand-in for a headset's microphone: no profile, graph rate.
const _loopback = '''
[{"name":"bluez_input.AA:BB:CC","description":"WH-1000XM4","monitor_source":"",
  "sample_specification":"float32le 1ch 48000Hz",
  "properties":{"device.api":"bluez5","device.bus":"bluetooth",
    "bluez5.loopback":"true"}}]''';

String _card(String profile) =>
    '[{"name":"bluez_card.AA_BB_CC","active_profile":"$profile"}]';

void main() {
  test('pulse sources give kind, real rate and channels', () {
    final found = parsePulseFacts(_sources);
    expect(found.keys, [
      'pulse:alsa_input.usb-Blue_Yeti',
      'pulse:bluez_input.AA_BB.0',
      'pulse:alsa_input.pci-0000',
    ]);
    final yeti = found['pulse:alsa_input.usb-Blue_Yeti']!;
    expect((yeti.kind, yeti.rate, yeti.channels), (AudioKind.usb, 48000, 2));
    final pods = found['pulse:bluez_input.AA_BB.0']!;
    expect((pods.kind, pods.rate), (AudioKind.handsFree, 16000));
    expect(found['pulse:alsa_input.pci-0000']!.kind, AudioKind.builtIn);
  });

  test('a sink is kept although it names a monitor', () {
    final spk = parsePulseFacts(_sinks)['pulse:spk']!;
    expect((spk.kind, spk.rate), (AudioKind.usb, 48000));
  });

  test("a headset's card profile says hands-free when its source cannot", () {
    DeviceFacts mic(String? cards) =>
        parsePulseFacts(_loopback, cards: cards)['pulse:bluez_input.AA:BB:CC']!;
    expect(mic(_card('headset-head-unit')).kind, AudioKind.handsFree);
    expect(mic(_card('headset-head-unit-cvsd')).phoneQuality, isTrue);
    expect(mic(_card('a2dp-sink')).kind, AudioKind.bluetooth);
    expect(mic(null).phoneQuality, isFalse);
    // The stand-in runs at the graph's rate, which says nothing of the headset.
    expect(mic(_card('a2dp-sink')).rate, isNull);
  });

  test('native maps are read per platform, and what is missing stays unknown',
      () {
    final win = parseNativeFacts('windows', {
      'name': 'Headset (WH-1000XM4 Hands-Free)',
      'enumerator': 'BTHHFENUM',
      'formFactor': 5,
      'rate': 16000,
      'channels': 1,
    });
    expect((win.kind, win.rate), (AudioKind.handsFree, 16000));
    expect(parseNativeFacts('windows', {'enumerator': 'BTHENUM'}).kind,
        AudioKind.bluetooth);
    expect(
        parseNativeFacts('windows', {'enumerator': 'USB'}).kind, AudioKind.usb);
    expect(parseNativeFacts('windows', {'enumerator': 'HDAUDIO'}).kind,
        AudioKind.unknown);
    expect(
        parseNativeFacts('windows', {'enumerator': 'HDAUDIO', 'formFactor': 4})
            .kind,
        AudioKind.unknown);
    expect(parseNativeFacts('macos', {'transport': 'bltn'}).kind,
        AudioKind.builtIn);
    expect(parseNativeFacts('macos', {'transport': 'blue'}).kind,
        AudioKind.bluetooth);
    expect(parseNativeFacts('ios', {'portType': 'BluetoothHFP'}).kind,
        AudioKind.handsFree);
    expect(parseNativeFacts('ios', {'portType': 'MicrophoneBuiltIn'}).kind,
        AudioKind.builtIn);
    // AudioDeviceInfo.TYPE_BLUETOOTH_SCO
    expect(parseNativeFacts('android', {'type': 7}).kind, AudioKind.handsFree);
    final none = parseNativeFacts('android', const {});
    expect(
        (none.kind, none.rate, none.channels), (AudioKind.unknown, null, null));
  });

  test('a shared name keeps only maker and model words', () {
    expect(publicDeviceName("Anna's AirPods Pro"), 'AirPods Pro');
    expect(publicDeviceName('Headset (WH-1000XM4 Hands-Free)'),
        'Headset WH-1000XM4 Hands-Free');
    expect(
        publicDeviceName('Bob Smith iPhone Microphone'), 'iPhone Microphone');
    expect(publicDeviceName("Marie's Buds"), 'Buds');
    expect(publicDeviceName('Kevin'), '');
  });

  test('a name that is also a model word never gets through', () {
    const cases = {
      "Max's Logitech G435 Wireless Headset": 'Logitech G435 Wireless Headset',
      'Max’s iPhone Microphone': 'iPhone Microphone',
      'AirPods de Max': 'AirPods',
      'AirPods von Max’': 'AirPods',
      "Scarlett's Headphones": 'Headphones',
      'Headset Marshall': 'Headset',
      'Samson Headset': 'Headset',
      "Blue's Buds": 'Buds',
      'Max': '',
      'Maxíme': '',
      'José García': '',
      'Анна Петрова': '',
      'Макс AirPods Max': 'AirPods Max',
      '小明的AirPods': '',
      'Max의 AirPods': 'AirPods',
      'سماعة محمد': '',
    };
    cases.forEach((raw, shared) {
      expect(publicDeviceName(raw), shared, reason: raw);
    });
  });

  test('codes that belong to one device or person never get through', () {
    const cases = {
      'Headset F4:0E:B5:D2:A1:C7': 'Headset',
      'bluez_input.F4_0E_B5_D2_A1_C7': 'input',
      'Buds AA1122334455': 'Buds',
      'Jabra SN12345': 'Jabra',
      'KIM2001 AirPods': 'AirPods',
      'MAX1990 Headset': 'Headset',
      'Blue´s Buds': 'Buds',
      'Blue`s Buds': 'Buds',
      '/home/zzkevin/zzmic.wav': '',
    };
    cases.forEach((raw, shared) {
      expect(publicDeviceName(raw), shared, reason: raw);
    });
  });

  test('well known model codes stay readable', () {
    for (final code in [
      'WH-1000XM4', 'WF-1000XM5', 'WH-CH720N', 'G435', 'G733', 'C920', //
      'MV7', 'SM7B', 'QC35', 'Q2U', 'AT2020USB', 'ATR2100X', 'HD560S', 'H390',
    ]) {
      expect(publicDeviceName('Headset ($code)'), 'Headset $code');
    }
  });

  test('a model word that is also a name stays beside its maker', () {
    expect(publicDeviceName('AirPods Max'), 'AirPods Max');
    expect(publicDeviceName('Focusrite Scarlett Solo'), 'Focusrite Scarlett');
    expect(publicDeviceName('Samson Q2U Microphone'), 'Samson Q2U Microphone');
    expect(publicDeviceName('SteelSeries Sonar - Microphone'),
        'SteelSeries Sonar Microphone');
    expect(publicDeviceName('Built-in Audio Analog Stereo'),
        'Built-in Audio Analog Stereo');
  });

  test('phone quality needs a measured low rate or a certain hands-free kind',
      () {
    const low = DeviceFacts(rate: 16000, kind: AudioKind.usb);
    const hfp = DeviceFacts(kind: AudioKind.handsFree);
    const bt = DeviceFacts(kind: AudioKind.bluetooth);
    expect(low.phoneQuality, isTrue);
    expect(hfp.phoneQuality, isTrue);
    expect(bt.phoneQuality, isFalse);
    // Hands-free can carry 24 or 32 kHz, which is not phone quality.
    for (final rate in [24000, 32000]) {
      final wide = DeviceFacts(kind: AudioKind.handsFree, rate: rate);
      expect(wide.phoneQuality, isFalse);
    }
    expect(const DeviceFacts().phoneQuality, isFalse);
  });

  test('the report line names kind, rate, channels and how it was chosen', () {
    expect(
      deviceLine(
          'mic',
          const DeviceFacts(
              name: "Anna's AirPods",
              kind: AudioKind.handsFree,
              rate: 16000,
              channels: 1),
          picked: false),
      'audio-facts mic: "AirPods" kind=hands-free rate=16000 channels=1 system default',
    );
    expect(deviceLine('speaker', null, picked: true),
        'audio-facts speaker: kind=unknown rate=unknown channels=unknown picked');
  });

  test('the codec line comes from what was negotiated', () {
    expect(
      codecLine([
        (
          id: 'c1',
          type: 'codec',
          values: {
            'mimeType': 'audio/red',
            'sdpFmtpLine': '111/111',
          }
        ),
        (
          id: 'c2',
          type: 'codec',
          values: {
            'mimeType': 'audio/opus',
            'sdpFmtpLine': 'minptime=10;useinbandfec=1',
          }
        ),
        (
          id: 'o',
          type: 'outbound-rtp',
          values: {
            'kind': 'audio',
            'codecId': 'c1',
            'targetBitrate': 48000,
          }
        ),
      ]),
      'audio-facts codec: opus red=on fec=on dtx=off target=48kbps',
    );
    // With RED the sender's stats name only opus; the publish options say it is on.
    expect(
      codecLine([
        (
          id: 'c',
          type: 'codec',
          values: {'mimeType': 'audio/opus', 'sdpFmtpLine': 'useinbandfec=1'}
        ),
        (
          id: 'o',
          type: 'outbound-rtp',
          values: {'kind': 'audio', 'codecId': 'c'}
        ),
      ], redAsked: true),
      'audio-facts codec: opus red=on fec=on dtx=off target=unknown',
    );
    expect(codecLine(const []), isNull);
  });

  test("macOS's \"default\" entry and its twin are one device", () {
    Map<String, Object> mic(String id, String name, {bool isDefault = false}) =>
        {'id': id, 'default': isDefault, 'name': name, 'rate': 48000};
    final raw = {
      'inputs': [
        mic('uid-a', 'Desk mic'),
        mic('default', 'Desk mic', isDefault: true),
        mic('uid-b', 'Webcam'),
      ],
    };
    for (final chosen in [null, 'default']) {
      final found = parseNativeSnapshot('macos', raw, chosenInput: chosen);
      expect(found.inputs.keys, ['uid-a', 'uid-b']);
      expect(found.inputId, 'uid-a');
    }
    // Alone it is all there is to go by.
    final alone = parseNativeSnapshot('macos', {
      'inputs': [mic('default', 'Desk mic', isDefault: true)],
    });
    expect(alone.inputId, 'default');
  });
}
