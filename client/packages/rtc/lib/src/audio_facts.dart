// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a call report says about the microphone, speaker and sound chain.
///
/// A device name can hold a person's name, so a shared line keeps only the
/// words [publicDeviceName] knows; the raw name never leaves this process.
library;

enum AudioKind {
  builtIn('built in'),
  usb('usb'),
  bluetooth('bluetooth'),
  handsFree('hands-free'),
  unknown('unknown');

  const AudioKind(this.words);
  final String words;
}

/// The highest capture rate that still sounds like a phone call.
const int kPhoneQualityRate = 16000;

/// One device as the platform reports it; null and [AudioKind.unknown] mean the platform did not say.
class DeviceFacts {
  const DeviceFacts({
    this.name = '',
    this.kind = AudioKind.unknown,
    this.rate,
    this.channels,
  });

  final String name;
  final AudioKind kind;
  final int? rate;
  final int? channels;

  /// A measured rate decides; the hands-free kind only speaks where there is none.
  bool get phoneQuality => switch (rate) {
        final rate? when rate > 0 => rate <= kPhoneQualityRate,
        _ => kind == AudioKind.handsFree,
      };
}

/// Words that name a maker or a model; anything else in a device name is dropped.
const _knownWords = {
  'airpods', 'akg', 'alienware', 'anker', 'apple', 'arctis', 'array', 'asus', //
  'astro', 'audio', 'audio-technica', 'beats', 'beyerdynamic', 'blackshark',
  'blue', 'bose', 'brio', 'buds', 'camera', 'cloud', 'corsair', 'creative',
  'elgato', 'epos', 'focusrite', 'freebuds', 'galaxy', 'hands-free',
  'headphones',
  'headset', 'huawei', 'hyperx', 'iphone', 'ipad', 'jabra', 'jbl', 'kraken',
  'lenovo', 'logitech', 'macbook', 'marshall', 'max', 'microphone', 'nvidia',
  'oneplus', 'pixel', 'plantronics', 'poly', 'pro', 'quadcast', 'razer',
  'realtek', 'rode', 'samson', 'samsung', 'scarlett', 'sennheiser', 'shure',
  'sony', 'soundcore', 'speakers', 'steelseries', 'studio', 'turtle', 'usb',
  'virtuoso', 'webcam', 'wireless', 'xbox', 'xiaomi', 'yeti',
};

/// Model codes such as `WH-1000XM4`, `G435` or `MV7`.
final _modelCode = RegExp(r'^[A-Z]{1,4}-?\d{1,5}[A-Z0-9]{0,5}$');

String publicDeviceName(String name) => [
      for (final word in name.split(RegExp(r'[^A-Za-z0-9-]+')))
        if (_knownWords.contains(word.toLowerCase()) ||
            _modelCode.hasMatch(word))
          word,
    ].join(' ');

String deviceLine(String role, DeviceFacts? facts, {required bool picked}) {
  final name = publicDeviceName(facts?.name ?? '');
  return 'audio-facts $role: ${name.isEmpty ? '' : '"$name" '}'
      'kind=${(facts?.kind ?? AudioKind.unknown).words} '
      'rate=${facts?.rate ?? 'unknown'} '
      'channels=${facts?.channels ?? 'unknown'} '
      '${picked ? 'picked' : 'system default'}';
}
