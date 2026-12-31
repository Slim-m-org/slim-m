// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one way text goes to the clipboard: copied or refused, then said (decision 0018).
library;

import 'package:flutter/services.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../providers/toasts.dart';

/// Takes the toasts rather than a `ref`, since the surface may be gone by then.
Future<void> copyWithNotice(
  ToastsController toasts,
  String text,
  String said,
) async {
  try {
    await Clipboard.setData(ClipboardData(text: text));
  } on Object catch (error, stack) {
    api.reportFailure(api.LogTag.ui, 'copy to the clipboard', error, stack);
    // A toast that stays, since the menu that asked may be gone (decision 0018).
    toasts.show(
      'Could not copy to the clipboard.',
      severity: AppToastSeverity.error,
      duration: Duration.zero,
    );
    return;
  }
  toasts.show(said, severity: AppToastSeverity.success);
}
