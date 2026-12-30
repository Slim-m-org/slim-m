// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The new account limits on one member, inside Moderate: how long is left, and lifting them.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../../widgets/run_guarded.dart';
import '../providers/member_new_account.dart';

class MemberNewAccountSection extends ConsumerStatefulWidget {
  const MemberNewAccountSection({required this.userId, super.key});

  final String userId;

  @override
  ConsumerState<MemberNewAccountSection> createState() =>
      _MemberNewAccountSectionState();
}

class _MemberNewAccountSectionState
    extends ConsumerState<MemberNewAccountSection>
    with GuardedActionState<MemberNewAccountSection> {
  bool _lifting = false;

  Future<void> _lift() async {
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _lifting = true);
    final ok = await guard(
      whatFailed: 'lift the new account limits',
      action: () => liftNewAccountLimits(container, widget.userId),
    );
    if (!mounted) return;
    setState(() => _lifting = false);
    if (ok) container.invalidate(memberNewAccountProvider(widget.userId));
  }

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(myPermissionsProvider).hasPermission(Perm.kickMembers)) {
      return const SizedBox.shrink();
    }
    final left = ref.watch(memberNewAccountProvider(widget.userId)).valueOrNull;
    if (left == null) return const SizedBox.shrink();
    final wait = formatRemaining(Duration(seconds: left));
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const AppMenuDivider(),
        AppMenuLabel('New account: limited for $wait more'),
        AppMenuItem(
          label: 'Lift limits',
          leading: AppIcons.check,
          onTap: _lifting ? null : _lift,
        ),
        if (actionError != null)
          Padding(
            padding: const EdgeInsets.all(AppSpacing.s8),
            child: AppErrorState(
              message: actionError!,
              onDismiss: clearActionError,
            ),
          ),
      ],
    );
  }
}
