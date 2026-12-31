// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The search field above a settings list, quiet beside the cards under it.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class SettingsFilterField extends StatelessWidget {
  const SettingsFilterField({
    super.key,
    required this.controller,
    required this.label,
    required this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;

  /// The placeholder, which is also what a screen reader says.
  final String label;
  final ValueChanged<String> onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) => AppInput(
    controller: controller,
    placeholder: label,
    semanticLabel: label,
    quiet: true,
    icon: Icon(
      AppIcons.search,
      size: AppSizes.icon16,
      color: Theme.of(context).extension<AppTokens>()!.textSecondary,
    ),
    onChanged: onChanged,
    onSubmitted: onSubmitted,
  );
}
