// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../settings/widgets/settings_detail_row.dart';
import '../providers/claim_requests.dart';
import 'claim_code_sheet.dart';

/// The last resort: somebody has to be there to hand out the code.
class ClaimCodeRow extends StatelessWidget {
  const ClaimCodeRow({super.key});

  Future<void> _enter(BuildContext context) async {
    final container = ProviderScope.containerOf(context, listen: false);
    await showClaimAccountSheet(context);
    container.invalidate(myClaimsProvider);
  }

  @override
  Widget build(BuildContext context) => SettingsDetailRow(
    icon: AppIcons.resetCode,
    title: 'I have a code',
    detail: 'A claim code from an administrator of this Space.',
    trailing: AppButton(
      label: 'Enter code',
      semanticLabel: 'Enter a claim code',
      size: AppButtonSize.sm,
      onPressed: () => unawaited(_enter(context)),
    ),
    stackTrailingWhenNarrow: true,
    stackBelowWidth: 300,
  );
}
