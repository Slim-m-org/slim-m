// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one way text goes to the clipboard: copied, then said (decision 0018).
library;

import 'package:flutter/services.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/toasts.dart';

/// Takes the toasts rather than a `ref`, since the surface may be gone by then.
Future<void> copyWithNotice(
  ToastsController toasts,
  String text,
  String said,
) async {
  await Clipboard.setData(ClipboardData(text: text));
  toasts.show(said, severity: AppToastSeverity.success);
}
