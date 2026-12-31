// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a call report says about the microphone, speaker and sound chain.
///
/// A device name can hold a person's name, so a logged line keeps only the
/// words [publicDeviceName] knows.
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

/// Words that name a maker, a model or a kind of device; anything else in a device name is dropped.
const _knownWords = {
  'airpods', 'akg', 'alienware', 'analog', 'anker', 'apple', 'arctis', //
  'array', 'asus', 'astro', 'audio', 'audio-technica', 'beats',
  'beyerdynamic', 'blackshark', 'blue', 'bose', 'brio', 'broadcast', 'buds',
  'built-in', 'cable', 'camera', 'cloud', 'corsair', 'creative', 'default',
  'desk', 'device', 'digital', 'displayport', 'easyeffects', 'elgato', 'epos',
  'focusrite', 'freebuds', 'galaxy', 'hands-free', 'hdmi', 'headphones',
  'headset', 'huawei', 'hyperx', 'input', 'internal', 'ipad', 'iphone',
  'jabra', 'jbl', 'kraken', 'krisp', 'lenovo', 'line', 'logitech', 'macbook',
  'max', 'mic', 'microphone', 'mono', 'monitor', 'nvidia', 'obs', 'oneplus',
  'output', 'pixel', 'plantronics', 'poly', 'pro', 'quadcast', 'razer',
  'realtek', 'rode', 'rtx', 'samson', 'samsung', 'scarlett', 'sennheiser',
  'shure', 'sonar', 'sony', 'soundcore', 'speakers', 'steam', 'steelseries',
  'stereo', 'streaming', 'studio', 'surround', 'turtle', 'usb', 'virtual',
  'virtuoso', 'voicemeeter', 'webcam', 'wireless', 'xbox', 'xiaomi', 'yeti',
};

/// Model words that are also first names, each kept only right after its product.
const _onlyAfter = {'max': 'airpods', 'scarlett': 'focusrite'};

/// Codes of known product lines only: a serial number, a nickname with a year
/// and a part of a Bluetooth address have the same shape.
final _modelCode = RegExp(r'^(?:'
    r'W[FHI]-(?:CH|SP|XB|C)?\d{3,4}(?:XM\d|N)?|'
    r'ATH-[A-Z]{1,3}\d{2,4}[A-Z]{0,2}|AT\d{4}(?:USB)?|ATR\d{4}[A-Z]?|'
    r'G\d{3}X?|C9\d{2}[A-Z]?|H\d{3}[A-Z]?|MV\d{1,2}[A-Z]?|SM\d{1,2}[A-Z]?|'
    r'QC\d{2}|Q[29]U|HD\d{3}[A-Z]?|DT\d{3}'
    r')$');

final _possessive =
    RegExp(r"[\p{L}\p{M}\p{N}-]+['’‘`´′＇]s?(?!\p{L})", unicode: true);

/// Letters of every script stay in a word, so no part of a longer name reads as a known one.
final _wordBreak = RegExp(r'[^\p{L}\p{M}\p{N}-]+', unicode: true);

String publicDeviceName(String name) {
  final words = name.replaceAll(_possessive, ' ').split(_wordBreak);
  bool keep(int i) {
    final word = words[i];
    final lower = word.toLowerCase();
    if (_modelCode.hasMatch(word)) return true;
    if (!_knownWords.contains(lower)) return false;
    if (_onlyAfter[lower] case final product?) {
      return i > 0 && words[i - 1].toLowerCase() == product;
    }
    // Samson is a maker only when its model follows.
    return lower != 'samson' ||
        (i + 1 < words.length && _modelCode.hasMatch(words[i + 1]));
  }

  return [
    for (var i = 0; i < words.length; i++)
      if (keep(i)) words[i],
  ].join(' ');
}

/// [publicDeviceName] for a log line, which has to say something.
String logDeviceName(String label) {
  final shared = publicDeviceName(label);
  return shared.isEmpty ? 'unnamed' : shared;
}

String deviceLine(String role, DeviceFacts? facts, {required bool picked}) {
  final name = publicDeviceName(facts?.name ?? '');
  return 'audio-facts $role: ${name.isEmpty ? '' : '"$name" '}'
      'kind=${(facts?.kind ?? AudioKind.unknown).words} '
      'rate=${facts?.rate ?? 'unknown'} '
      'channels=${facts?.channels ?? 'unknown'} '
      '${picked ? 'picked' : 'system default'}';
}
