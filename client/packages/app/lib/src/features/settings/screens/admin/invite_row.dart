// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One invite in the list: its state, what it grants, and copying or revoking it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../format.dart';
import '../../../../invite_link.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../providers/toasts.dart';
import '../../../../widgets/confirm_dialog.dart';
import '../../../../widgets/copy_with_notice.dart';
import '../../../../widgets/run_guarded.dart';
import '../../providers/display_preferences.dart';
import '../../providers/new_invite.dart';
import '../../widgets/settings_entity_row.dart';

/// Copies the whole invite - server and code in one https link - which is what
/// somebody being invited actually needs.
void copyInviteLink(WidgetRef ref, String code) {
  final link = buildInviteLink(server: ref.read(serverUrlProvider), code: code);
  unawaited(
    copyWithNotice(
      ref.read(toastsProvider.notifier),
      link,
      'Invite link copied.',
    ),
  );
}

/// Copies the bare code, still worth keeping: reading six characters down a
/// phone is sometimes the right move, and a link is unreadable aloud.
void copyInviteCode(WidgetRef ref, String code) {
  unawaited(
    copyWithNotice(
      ref.read(toastsProvider.notifier),
      code,
      'Invite code copied.',
    ),
  );
}

/// Which state badge an invite gets, or null for a usable code with nothing
/// to flag.
///
/// Order matters when more than one applies. Revoked always wins: it is a
/// deliberate admin action, not an arithmetic fact, and stays true regardless
/// of uses or expiry. Fully used is checked before expiry because the uses
/// pair already on the row (`10/10 uses`) is the more concrete explanation;
/// an invite that is both spent and past its date is still spent first. A
/// server that reports `usable: false` for neither reason (a future case
/// this client cannot yet name) still gets a label rather than none.
(AppBadgeVariant, String)? _inviteBadge(api.Invite invite, int nowMs) {
  if (invite.revoked) return (AppBadgeVariant.warn, 'Revoked');
  if (invite.usable) return null;
  if (invite.maxUses != null && invite.uses >= invite.maxUses!) {
    return (AppBadgeVariant.tag, 'Fully used');
  }
  if (invite.expiresAt != null && invite.expiresAt! <= nowMs) {
    return (AppBadgeVariant.tag, 'Expired');
  }
  return (AppBadgeVariant.tag, 'Unusable');
}

/// What to say about the role an invite grants, or null for one that grants
/// none. Distinguishes "still loading" from "granted, but that role is gone"
/// so a resolved-but-missing id does not silently read as no grant at all.
String? _roleGrantLabel(String? roleId, AsyncValue<List<api.Role>> roles) {
  if (roleId == null) return null;
  return switch (roles) {
    AsyncData(:final value) =>
      'Grants ${value.where((r) => r.id == roleId).firstOrNull?.name ?? 'a since-removed role'}',
    _ => 'Grants a role',
  };
}

String _usesLabel(api.Invite invite) => invite.maxUses == null
    ? countOf(invite.uses, 'use', 'uses')
    : '${invite.uses}/${countOf(invite.maxUses!, 'use', 'uses')}';

/// A link nobody can use any more says its date, not the days it would have left.
String _expiryLabel(api.Invite invite, DateTime now) {
  final expiresAt = invite.expiresAt;
  if (expiresAt == null) return 'Never expires';
  final left = DateTime.fromMillisecondsSinceEpoch(expiresAt).difference(now);
  if (left <= Duration.zero) return 'Expired ${formatDay(expiresAt)}';
  return invite.usable ? _timeLeft(left) : 'Expires ${formatDay(expiresAt)}';
}

/// "6 days left", rounded to the nearest, so a link made for 7 days says 7.
String _timeLeft(Duration left) => switch (left) {
  _ when left.inHours >= 24 => countOf(
    (left.inMinutes / Duration.minutesPerDay).round(),
    'day left',
    'days left',
  ),
  _ when left.inMinutes >= 60 => countOf(
    (left.inMinutes / 60).round(),
    'hour left',
    'hours left',
  ),
  _ => countOf(left.inMinutes + 1, 'minute left', 'minutes left'),
};

class InviteRow extends ConsumerStatefulWidget {
  const InviteRow({super.key, required this.invite});

  final api.Invite invite;

  @override
  ConsumerState<InviteRow> createState() => _InviteRowState();
}

class _InviteRowState extends ConsumerState<InviteRow> with GuardedActionState {
  bool _busy = false;

  Future<void> _revoke() async {
    final confirmed = await confirmDangerousAction(
      context,
      title: 'Revoke this invite?',
      message:
          'Anyone holding "${widget.invite.code}" will no longer be '
          'able to redeem it. This cannot be undone.',
      confirmLabel: 'Revoke',
    );
    if (!confirmed || !mounted) return;

    setState(() => _busy = true);
    final ok = await guard(
      whatFailed: 'revoke the invite',
      action: () => ref.read(apiProvider).revokeInvite(widget.invite.code),
    );
    if (!mounted) return;
    if (ok) {
      ref.invalidate(invitesProvider);
      // Nobody should copy it from the top of the list any more.
      if (ref.read(newInviteProvider)?.code == widget.invite.code) {
        ref.read(newInviteProvider.notifier).state = null;
      }
      return;
    }
    setState(() => _busy = false);
  }

  /// The exact end is on the line for whoever presses it or points at it.
  Widget _terms(api.Invite invite, DateTime now) {
    final line = SettingsEntityDetail(
      '${_usesLabel(invite)} · ${_expiryLabel(invite, now)}',
      wrap: true,
    );
    final end = invite.expiresAt;
    if (end == null) return line;
    final at = formatDateTime(end, use24Hour: watchUse24Hour(ref, context));
    return Tooltip(
      message: 'Ends $at',
      triggerMode: TooltipTriggerMode.tap,
      child: line,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final invite = widget.invite;
    final now = DateTime.now();
    final badge = _inviteBadge(invite, now.millisecondsSinceEpoch);
    // Watched only for a role-granting invite, the one row needing the roles list at all.
    final roleGrantLabel = invite.roleGrant == null
        ? null
        : _roleGrantLabel(invite.roleGrant, ref.watch(rolesProvider));

    return SettingsEntityRow(
      headline: invite.code,
      headlineStyle: AppText.code,
      wholeHeadline: true,
      badge: badge == null
          ? null
          : AppBadge(variant: badge.$1, label: badge.$2),
      details: [
        _terms(invite, now),
        if (invite.createdByName != null)
          SettingsEntityDetail('Made by ${invite.createdByName}'),
        if (roleGrantLabel != null)
          SettingsEntityDetail(roleGrantLabel, tone: tokens.accent),
      ],
      // A revoked invite reserves the revoke slot rather than dropping it.
      actions: [
        AppIconButton(
          icon: AppIcons.link,
          semanticLabel: 'Copy link of invite ${invite.code}',
          tooltip: 'Copy link',
          onPressed: () => copyInviteLink(ref, invite.code),
        ),
        AppIconButton(
          icon: AppIcons.copy,
          semanticLabel: 'Copy code of invite ${invite.code}',
          tooltip: 'Copy code',
          onPressed: () => copyInviteCode(ref, invite.code),
        ),
        if (invite.usable)
          AppIconButton(
            icon: AppIcons.revoke,
            semanticLabel: 'Revoke invite ${invite.code}',
            tooltip: 'Revoke',
            variant: AppIconButtonVariant.danger,
            onPressed: _busy ? null : _revoke,
          )
        else
          null,
      ],
      error: actionError,
      onErrorRetry: _busy ? null : _revoke,
      onErrorDismiss: clearActionError,
    );
  }
}
