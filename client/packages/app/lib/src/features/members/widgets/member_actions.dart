// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Acting on one member, from the row's own context menu.
///
/// Split out of `member_pane.dart`, for the same reason
/// `message_action_handlers.dart` was split out of `channel_screen.dart`:
/// both need a [BuildContext] to put a snackbar in front of somebody, which
/// is not something the pure roster/presence layer in
/// `providers/member_presence.dart` needs at all.
///
/// The actions themselves live in `safety_actions.dart` and are shared with the
/// message context menu; these are the member row's names for them.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/app_lifecycle.dart' show phonePutAwayProvider;
import '../providers/member_moderation_error.dart';
import '../../channels/providers/dms.dart' show openDirectMessage;
import '../providers/member_presence.dart' show refreshRostersAfterModeration;
import '../../settings/providers/notification_schedule_controller.dart';
import '../../../routing/router_position.dart';
import '../../../routing/routes.dart';
import '../../../widgets/menu_outcome.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/run_guarded.dart';
import '../../voice/providers/dm_call_start.dart';
import 'safety_actions.dart';
import '../providers/member_actions.dart';
import '../../settings/providers/settings_actions.dart';

/// Files a report against a member, from the row's context menu.
///
/// Takes a [ProviderContainer] rather than a [WidgetRef] for the same reason
/// `safety_actions.dart` does: the caller dismisses the popover this is
/// offered from before the request answers.
Future<void> reportMember(
  BuildContext context,
  ProviderContainer container,
  api.UserProfile profile,
) => fileReport(
  context,
  container,
  subject: api.ReportSubject.user,
  subjectId: profile.id,
  subjectLabel: 'this member',
);

/// Opens a direct message with [profile] from the member card.
///
/// The card closes on tap, before the server answers, so a refusal (the other
/// person blocked you, or the request failed) is said on [host], which
/// outlives it.
Future<void> messageMember(
  BuildContext host,
  ProviderContainer container,
  api.UserProfile profile,
) async {
  final router = GoRouter.of(host);
  final where = routerPosition(router);
  final failure = await runGuarded(
    whatFailed:
        'open a conversation with ${api.notForLog(profile.displayName)}',
    action: () async {
      final channelId = await openDirectMessage(container, profile.id);
      if (host.mounted && routerPosition(router) == where) {
        router.go(Routes.channel(channelId));
      }
    },
  );
  if (failure != null && host.mounted) showMenuFailure(host, failure);
}

/// Opens a direct message with [profile] and starts a call in it, ringing them.
///
/// Same failure handling as [messageMember]: the card is already closed, so a
/// refusal is said on [host].
Future<void> callMember(
  BuildContext host,
  ProviderContainer container,
  api.UserProfile profile,
) async {
  final router = GoRouter.of(host);
  final where = routerPosition(router);
  final failure = await runGuarded(
    whatFailed: 'call ${api.notForLog(profile.displayName)}',
    action: () async {
      final channelId = await openDirectMessage(container, profile.id);
      final waited = host.mounted && routerPosition(router) == where;
      if (!waited && channelOnTop(router) != channelId) return;
      router.go(Routes.channel(channelId));
      // Nobody rings from a phone that was locked meanwhile.
      if (container.read(phonePutAwayProvider)) return;
      startDmCall(container.read, channelId);
    },
  );
  if (failure != null && host.mounted) showMenuFailure(host, failure);
}

/// Blocks a member from the row's context menu.
Future<void> blockMember(
  BuildContext context,
  ProviderContainer container,
  api.UserProfile profile,
) => blockUser(context, container, profile.id);

/// Unblocks a member from the row's context menu.
Future<void> unblockMember(
  BuildContext context,
  ProviderContainer container,
  api.UserProfile profile,
) => unblockUser(context, container, profile.id);

/// Toggles [profile] on or off the caller's own off-hours notification
/// schedule allow-list (`docs/decisions/0033-notification-schedule.md`) -
/// the member card's "notify me about this person off-hours" shortcut.
/// [currentlyAllowed] is read from the card at tap time rather than
/// re-fetched here, the same "decide from what the popover already knew"
/// shape [blockMember]/[unblockMember] split into two callers for; this one
/// stays a single toggle since there is only ever one menu row for it.
Future<void> toggleNotificationScheduleAllowedUser(
  BuildContext context,
  ProviderContainer container,
  api.UserProfile profile,
  bool currentlyAllowed,
) async {
  final client = container.read(settingsActionsProvider);
  final failure = await runGuarded(
    whatFailed: currentlyAllowed
        ? 'stop notifying you about this person off hours'
        : 'notify you about this person off hours',
    action: () => currentlyAllowed
        ? client.removeNotificationScheduleAllowedUser(profile.id)
        : client.addNotificationScheduleAllowedUser(profile.id),
  );
  if (failure == null) container.invalidate(notificationScheduleProvider);
  if (!context.mounted) return;
  showMenuOutcome(
    context,
    failure: failure,
    succeeded: currentlyAllowed
        ? 'Off hours now follow your usual schedule for this person.'
        : 'You will always be notified about this person, even off hours.',
  );
}

/// Bans a member from the Space, from their card.
///
/// [container] must be captured before the popover is dismissed: this awaits
/// a confirmation dialog first, and by the time it answers a `ref` would be
/// tied to a disposed element - exactly the bug `member_profile.dart` exists
/// to avoid.
Future<void> banMemberFromSpace(
  BuildContext host,
  ProviderContainer container,
  api.UserProfile profile,
) async {
  final name = profile.displayName;
  final reason = await confirmDangerousActionWithReason(
    host,
    title: 'Ban $name from this Space?',
    message:
        'They will be signed out and cannot sign in again, and any '
        'invites they handed out stop working. They lose their private '
        'threads. Everything they wrote stays, '
        'still shown as theirs. You can let them back in later. '
        'This does not stop them making a new account and rejoining, '
        'especially if this Space is open to anyone with a link.',
    confirmLabel: 'Ban',
  );
  if (reason == null) return;
  await _putOut(
    container,
    profile,
    whatFailed: 'ban ${api.notForLog(name)}',
    reason: reason,
    mayReturn: false,
  );
}

/// Removes a member who may come back, from their card.
Future<void> removeMemberMayReturn(
  BuildContext host,
  ProviderContainer container,
  api.UserProfile profile,
) async {
  final name = profile.displayName;
  final reason = await confirmDangerousActionWithReason(
    host,
    title: 'Remove $name from this Space?',
    message: profile.isBot
        ? 'The bot stays out until somebody who can ban members lets it back '
              'in. It loses its private threads. What it wrote stays.'
        : 'They will be signed out and lose their roles and private threads. '
              'They can come back by signing in again, unless new members are '
              'paused. What they wrote stays.',
    confirmLabel: 'Remove',
  );
  if (reason == null) return;
  await _putOut(
    container,
    profile,
    whatFailed: 'remove ${api.notForLog(name)}',
    reason: reason,
    mayReturn: true,
  );
}

Future<void> _putOut(
  ProviderContainer container,
  api.UserProfile profile, {
  required String whatFailed,
  required String reason,
  required bool mayReturn,
}) async {
  container.read(memberModerationErrorProvider.notifier).state = null;
  final failure = await runGuarded(
    whatFailed: whatFailed,
    action: () => container
        .read(memberActionsProvider)
        .removeMember(
          userId: profile.id,
          reason: reason.isEmpty ? null : reason,
          mayReturn: mayReturn,
        ),
  );
  if (failure == null) {
    refreshRostersAfterModeration(container);
  } else {
    container.read(memberModerationErrorProvider.notifier).state = failure;
  }
}
