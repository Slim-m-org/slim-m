// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Issuing a member a one-time password reset code, beside how members sign in.
///
/// A second way in, not the only one: [ResetCodeMenuItem] on a member's card
/// is the fastest route with the person already in front of you, and this one
/// is where an administrator looks for it. `POST /admin/users/{id}/reset-code`
/// asks for ADMINISTRATOR, more than the MANAGE_SERVER of the rows around it,
/// since a code is a way into somebody else's account.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../../action_labels.dart';
import '../../../members/widgets/member_picker.dart';
import '../../../members/widgets/reset_code_sheet.dart';
import '../../widgets/settings_detail_row.dart';

class ResetCodeRow extends StatelessWidget {
  const ResetCodeRow({super.key});

  @override
  Widget build(BuildContext context) => SettingsDetailRow(
    title: 'Password reset code',
    detail: 'For a member who is locked out.',
    trailing: AppButton(
      label: ActionLabels.createResetCode,
      variant: AppButtonVariant.secondary,
      size: AppButtonSize.sm,
      onPressed: () => _pickThenIssue(context),
    ),
  );
}

/// Chooses a member, then opens the issuing sheet for them. A cancelled pick
/// closes without issuing anything.
Future<void> _pickThenIssue(BuildContext context) async {
  final member = await pickMember(context);
  if (member == null || !context.mounted) return;
  await showResetCodeSheet(
    context,
    subjectId: member.id,
    subjectName: member.displayName,
  );
}
