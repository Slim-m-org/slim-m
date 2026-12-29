// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Answers an invite a member opened to their own Space: asks before taking
/// the role it gives, and otherwise says that it changed nothing.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../api_failure.dart';
import '../../../providers/providers.dart';
import '../../../providers/toasts.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/menu_outcome.dart';
import '../../../widgets/run_guarded.dart';
import '../providers/member_invite.dart';

class MemberInviteGate extends ConsumerWidget {
  const MemberInviteGate({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Watched, not listened to: it may be set before a switched-to shell exists.
    if (ref.watch(memberInviteProvider) != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) unawaited(_answer(context));
      });
    }
    return child;
  }

  Future<void> _answer(BuildContext context) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final code = container.read(memberInviteProvider);
    if (code == null) return;
    container.read(memberInviteProvider.notifier).state = null;
    final client = container.read(apiProvider);
    final String? role;
    try {
      role = switch (await client.checkInviteAsMember(code)) {
        api.InviteUsable(:final community) => community.roleName,
        _ => null,
      };
    } on api.ApiException catch (error, stack) {
      final failure = reportFailureSentence(
        api.LogTag.auth,
        'read that invite',
        error,
        stack,
      );
      if (context.mounted) showMenuFailure(context, failure);
      return;
    }
    if (!context.mounted) return;
    // An older server names no role, so this is all there is to say there too.
    if (role == null) {
      container
          .read(toastsProvider.notifier)
          .show('You are already in this Space. The invite changed nothing.');
      return;
    }
    final wanted = await confirmChoice(
      context,
      title: 'Do you want the role $role?',
      message: 'This invite gives it to you.',
      confirmLabel: 'Get the role',
      cancelLabel: 'No',
    );
    if (!wanted) return;
    final failure = await runGuarded(
      whatFailed: 'get the role',
      action: () => client.takeInviteRole(code),
    );
    if (!context.mounted) return;
    showMenuOutcome(
      context,
      failure: failure,
      succeeded: 'You now have the role $role.',
    );
  }
}
