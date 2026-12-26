// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A conversation row's one Notifications entry, and the submenu it opens with
/// mute, mentions only and off hours.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../providers/channel_notification_overrides_controller.dart';
import '../../settings/providers/notification_preference_controller.dart';
import 'row_menu_notifications.dart';

/// A row menu's width, grown with the text so the Notifications entry and its marked choice stay whole.
double notificationMenuWidth(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(240).clamp(240, 320);

/// The short word the Notifications entry shows beside its name.
String notificationStateLabel(api.NotificationPreference level) =>
    switch (level) {
      api.NotificationPreference.nothing => 'Muted',
      api.NotificationPreference.mentions => 'Mentions',
      api.NotificationPreference.everything => 'All',
    };

/// The level that applies: the channel's [own], else the account's preference once read.
///
/// In a [direct] conversation every message counts as a mention, so an account on
/// mentions hears all of it.
class _AppliedLevel extends ConsumerWidget {
  const _AppliedLevel(this.own, {required this.direct});

  final api.NotificationPreference? own;
  final bool direct;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(notificationPreferenceProvider).valueOrNull;
    final level =
        own ??
        (direct && account == api.NotificationPreference.mentions
            ? api.NotificationPreference.everything
            : account);
    if (level == null) return const SizedBox.shrink();
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Text(
      notificationStateLabel(level),
      style: AppText.caption.copyWith(color: tokens.textSecondary),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// The one Notifications row, opening the mute, mentions and off-hours choices as a submenu of the row menu.
Widget notificationsMenuItem(
  BuildContext context,
  ProviderContainer container,
  String channelId,
  VoidCallback close, {
  required String muteLabel,
  api.NotificationPreference? channelDefault,
  bool voiceChannel = false,
  bool direct = false,
}) {
  final current = container
      .read(channelNotificationOverridesProvider)
      .overrideFor(channelId);
  final muted =
      (current ?? channelDefault) == api.NotificationPreference.nothing;
  return AppSubmenuItem(
    label: 'Notifications',
    leading: muted ? AppIcons.notificationsOff : AppIcons.notificationsOn,
    trailing: _AppliedLevel(current ?? channelDefault, direct: direct),
    panelWidth: notificationMenuWidth(context),
    itemsBuilder: (_) => notificationMenuItems(
      context,
      container,
      channelId,
      close,
      muteLabel: muteLabel,
      channelDefault: channelDefault,
      voiceChannel: voiceChannel,
    ),
  );
}
