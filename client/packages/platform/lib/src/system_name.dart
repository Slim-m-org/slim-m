// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The system a bug report names: the operating system, or the browser on the web.
library;

import 'browser_name.dart';
import 'host_platform.dart';
import 'system_name_io.dart' if (dart.library.js_interop) 'system_name_web.dart'
    as impl;

String get reportSystemName {
  final agent = impl.browserUserAgent();
  return agent == null ? hostSystemDescription : describeBrowser(agent);
}
