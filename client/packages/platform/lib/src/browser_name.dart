// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A user agent cut down to the browser, its major version and the system.
library;

/// Order matters: Edge and Chrome on iOS also claim to be Safari.
const _browsers = [
  ('Edge', r'Edg(?:e|A|iOS)?/(\d+)'),
  ('Firefox', r'(?:Firefox|FxiOS)/(\d+)'),
  ('Chrome', r'(?:Chrome|CriOS)/(\d+)'),
  ('Safari', r'Version/(\d+)[\d.]* (?:Mobile/\S+ )?Safari'),
];

const _systems = [
  ('iOS', 'iPhone|iPad|iPod'),
  ('Android', 'Android'),
  ('Windows', 'Windows'),
  ('macOS', 'Mac OS X'),
  ('Linux', 'Linux'),
];

/// Such as `Firefox 145 on Linux`; never the whole agent string.
String describeBrowser(String userAgent) {
  var browser = 'an unknown browser';
  for (final (name, pattern) in _browsers) {
    if (RegExp(pattern).firstMatch(userAgent) case final match?) {
      browser = '$name ${match.group(1)}';
      break;
    }
  }
  for (final (name, pattern) in _systems) {
    if (RegExp(pattern).hasMatch(userAgent)) return '$browser on $name';
  }
  return browser;
}
