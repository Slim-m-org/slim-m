// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The question every sign-out asks first: it wipes that account's local
/// store, and with it any send that never left.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../../../widgets/confirm_dialog.dart';
import '../providers/account_services.dart' show ProviderReader;

/// Whether to go ahead: true at once with nothing unsent in the store [read]
/// reaches, otherwise what the person answers when told how many would go.
Future<bool> confirmSignOutLosingUnsent(
  BuildContext context,
  ProviderReader read,
) async {
  final unsent = await _unsentCount(read);
  if (unsent == 0) return true;
  if (!context.mounted) return false;
  return confirmDangerousAction(
    context,
    title: 'Sign out?',
    message: unsent == 1
        ? '1 message has not been sent yet. Signing out deletes it.'
        : '$unsent messages have not been sent yet. Signing out deletes them.',
    confirmLabel: 'Sign out',
  );
}

Future<int> _unsentCount(ProviderReader read) async {
  try {
    return await (await read(storeProvider.future)).unsentCount();
  } on Object catch (error, stack) {
    api.reportFailure(api.LogTag.data, 'count unsent messages', error, stack);
    return 0;
  }
}

/// Whether the account behind [read] is a trial one; its profile is fetched when nothing on screen did, as for a server not shown yet.
Future<bool> _isTrial(ProviderReader read) async {
  final known = read(effectiveMeProvider);
  if (known != null) return known.trial;
  try {
    final me = await read(meProvider.future).timeout(_profileWait);
    return me.trial;
  } on Object catch (error, stack) {
    api.reportFailure(api.LogTag.auth, 'read the account kind', error, stack);
    return false;
  }
}

const _profileWait = Duration(seconds: 4);

/// What the person chose when signing out.
enum SignOutChoice { cancel, signOut, deleteTrial }

/// Asks, then signs out through [signOut], and asks again while a trial account
/// could not be deleted.
///
/// [keepsUnsent] when the same person signs in again, which deletes nothing to warn about.
Future<void> askAndSignOut(
  BuildContext context,
  ProviderReader read,
  Future<bool> Function({required bool deleteTrial}) signOut, {
  bool keepsUnsent = false,
}) async {
  var notDeleted = false;
  while (true) {
    final choice = await askSignOut(
      context,
      read,
      keepsUnsent: keepsUnsent,
      notDeleted: notDeleted,
    );
    if (choice == SignOutChoice.cancel) return;
    if (await signOut(deleteTrial: choice == SignOutChoice.deleteTrial)) return;
    if (!context.mounted) return;
    notDeleted = true;
  }
}

/// [confirmSignOutLosingUnsent], and for a trial account first the question
/// its sign-out is really about: it has no password to come back with.
Future<SignOutChoice> askSignOut(
  BuildContext context,
  ProviderReader read, {
  bool keepsUnsent = false,
  bool notDeleted = false,
}) async {
  var choice = SignOutChoice.signOut;
  if (notDeleted || await _isTrial(read)) {
    if (!context.mounted) return SignOutChoice.cancel;
    choice =
        await showAppSheet<SignOutChoice>(
          context,
          builder: (context) => _TrialSignOutSheet(notDeleted: notDeleted),
        ) ??
        SignOutChoice.cancel;
    if (choice == SignOutChoice.cancel) return choice;
  }
  if (!context.mounted) return SignOutChoice.cancel;
  if (keepsUnsent || choice == SignOutChoice.deleteTrial) return choice;
  return await confirmSignOutLosingUnsent(context, read)
      ? choice
      : SignOutChoice.cancel;
}

class _TrialSignOutSheet extends StatelessWidget {
  const _TrialSignOutSheet({required this.notDeleted});

  /// The person asked for the deletion and the server did not do it.
  final bool notDeleted;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    void pick(SignOutChoice choice) => Navigator.of(context).pop(choice);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        0,
        AppSpacing.s16,
        AppSpacing.s16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Sign out of a trial account?',
              style: AppText.body.copyWith(
                color: tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.s8),
          Text(
            'It has no password, so you cannot sign back in. Keep it and it '
            'goes after 7 days without a visit, or delete it now.',
            style: AppText.body.copyWith(color: tokens.textSecondary),
          ),
          if (notDeleted) ...[
            const SizedBox(height: AppSpacing.s12),
            const AppErrorState(
              message: 'Could not delete the account. You are still signed in.',
            ),
          ],
          const SizedBox(height: AppSpacing.s16),
          AppButton(
            label: 'Keep it for now',
            variant: AppButtonVariant.secondary,
            onPressed: () => pick(SignOutChoice.signOut),
          ),
          const SizedBox(height: AppSpacing.s8),
          AppButton(
            label: 'Delete it now',
            variant: AppButtonVariant.danger,
            onPressed: () => pick(SignOutChoice.deleteTrial),
          ),
          const SizedBox(height: AppSpacing.s8),
          AppButton(
            label: 'Cancel',
            variant: AppButtonVariant.ghost,
            onPressed: () => pick(SignOutChoice.cancel),
          ),
        ],
      ),
    );
  }
}
