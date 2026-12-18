// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The square tile that stands for a web app in the chat card and the launcher.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class WebAppThumb extends StatelessWidget {
  const WebAppThumb({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    const side = AppSizes.icon32 + AppSpacing.s8;
    return Container(
      width: side,
      height: side,
      decoration: BoxDecoration(
        color: tokens.accentSoft,
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: Icon(
        AppIcons.playing,
        size: AppSizes.icon20,
        color: tokens.accent,
      ),
    );
  }
}
