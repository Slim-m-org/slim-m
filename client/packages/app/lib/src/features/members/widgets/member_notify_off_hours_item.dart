// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The member card's "notify me about this person off hours" action.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../settings/providers/notification_schedule_controller.dart';
import 'member_actions.dart';
import 'profile_card_actions.dart';

/// Whether their messages come through off hours, as the act that changes it.
ProfileAct notifyOffHoursAct(
  WidgetRef ref, {
  required BuildContext host,
  required api.UserProfile profile,
  required void Function(Future<void> Function(ProviderContainer container))
  run,
}) {
  final allowed =
      ref
          .watch(notificationScheduleProvider)
          .valueOrNull
          ?.allowedUserIds
          .contains(profile.id) ??
      false;
  return ProfileAct(
    label: allowed ? 'Stop off-hours notifications' : 'Notify me off hours',
    icon: allowed ? AppIcons.notificationsOff : AppIcons.notificationsOn,
    onTap: () => run(
      (container) => toggleNotificationScheduleAllowedUser(
        host,
        container,
        profile,
        allowed,
      ),
    ),
  );
}
