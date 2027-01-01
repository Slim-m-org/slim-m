// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A quiet button that stands alone under text, its words lined up with it.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class FlushQuietButton extends StatelessWidget {
  const FlushQuietButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.disabled = false,
  });

  final String label;
  final VoidCallback onPressed;
  final bool disabled;

  /// Pulled out by the button's own padding, so only its hover fill overhangs.
  @override
  Widget build(BuildContext context) => Transform.translate(
    offset: Offset(
      Directionality.of(context) == TextDirection.rtl
          ? AppSpacing.s16
          : -AppSpacing.s16,
      0,
    ),
    child: AppButton(
      label: label,
      variant: AppButtonVariant.ghost,
      wrapLabel: true,
      disabled: disabled,
      onPressed: onPressed,
    ),
  );
}
