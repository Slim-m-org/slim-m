// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Why the registry withdrew the version on offer, said before anybody installs it.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class DockWithdrawnNote extends StatelessWidget {
  const DockWithdrawnNote({super.key, required this.reason});

  final String reason;

  @override
  Widget build(BuildContext context) => AppCallout(
    tone: AppCalloutTone.warn,
    child: Text(
      'The registry withdrew this version: $reason',
      style: AppText.caption.copyWith(
        color: Theme.of(context).extension<AppTokens>()!.textPrimary,
      ),
    ),
  );
}
