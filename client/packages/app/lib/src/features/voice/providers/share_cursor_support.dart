// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a screen share can carry a mouse pointer at all.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_platform/platform.dart';

/// A phone's share is the touch screen, which has no pointer to show.
bool shareCursorOffered() => !isAndroidHost && !isIOSHost;

/// A provider so a test can say which kind of device this is.
final shareCursorOfferedProvider = Provider<bool>(
  (ref) => shareCursorOffered(),
);
