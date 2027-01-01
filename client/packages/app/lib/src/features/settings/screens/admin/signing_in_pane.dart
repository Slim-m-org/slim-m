// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How members sign in: the two-factor rule (MANAGE_SERVER) and one-time reset
/// codes (ADMINISTRATOR), each left out for who may not use it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../permissions.dart';
import '../../../../providers/admin_providers.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/totp_policy_row.dart';
import 'reset_code_row.dart';

class SigningInPane extends ConsumerWidget {
  const SigningInPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final permissions = ref.watch(myPermissionsProvider);
    return SettingsSectionCard(
      topGap: kSettingsFirstCardGap,
      children: [
        if (permissions.hasPermission(Perm.manageServer)) const TotpPolicyRow(),
        if (permissions.hasPermission(Perm.administrator)) const ResetCodeRow(),
      ],
    );
  }
}
