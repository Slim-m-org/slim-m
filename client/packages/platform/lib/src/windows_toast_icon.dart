// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where the bundled slim-m icon sits for a Windows toast header.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

const _bundledIcon = 'data/flutter_assets/assets/icons/tray_icon.png';

/// The icon file beside [resolvedExecutable], or null when it is not there.
///
/// The toast plugin registers this path under the AppUserModelID; without one the header shows blank space.
String? windowsToastIconPath(
  String resolvedExecutable, {
  bool Function(String path)? exists,
}) {
  final path = p.join(p.dirname(resolvedExecutable), _bundledIcon);
  return (exists ?? (f) => File(f).existsSync())(path) ? path : null;
}
