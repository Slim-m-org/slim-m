// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one create button in a settings page's title bar: a plus on a phone.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class SettingsCreateButton extends StatelessWidget {
  const SettingsCreateButton({
    super.key,
    required this.label,
    required this.onPressed,
  });

  final String label;

  /// Null shows it disabled.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    // Most titles leave no room for the words on a phone, so no page has them there.
    if (MediaQuery.sizeOf(context).width < kCompactWidth) {
      return AppIconButton(
        icon: AppIcons.add,
        semanticLabel: label,
        tooltip: label,
        onPressed: onPressed,
      );
    }
    return AppButton(
      label: label,
      icon: AppIcons.add,
      disabled: onPressed == null,
      onPressed: onPressed,
    );
  }
}
