// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The notification schedule's two off-hours allow-lists (people and
/// channels), each an inline expander rather than a second sheet stacked on
/// top of `notification_schedule_section.dart`'s own - the desktop-vs-mobile
/// guide's rule against nested modals.
///
/// Split out of `notification_schedule_section.dart` purely to stay under
/// this repo's line budget.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'admin/overwrite_target_picker_sheets.dart';
import 'package:slimm_data/data.dart' show Channel;
import '../../members/providers/avatar_subject.dart';
import '../../members/providers/person_name.dart';
import '../../channels/widgets/channel_kind_icon.dart' show ChannelGlyphKind;
import 'package:slimm_design_system/design_system.dart';

import '../../members/providers/member_presence.dart' show membersProvider;
import '../providers/notification_schedule_controller.dart';
import '../../../providers/providers.dart';
import '../../members/widgets/member_picker.dart';
import '../../../widgets/run_guarded.dart';
import 'notification_schedule_write.dart';
import 'settings_hairline.dart';
import 'settings_section_header.dart';
import '../../members/widgets/user_avatar.dart';
import '../../members/providers/profile_colour.dart';

/// "Always notify me about" - People: the member card's own shortcut
/// (`member_card_notification_schedule_action.dart`) writes to the same
/// list this reads, so an addition made there shows up here the next time
/// this section is opened.
class NotificationScheduleAllowedPeople extends ConsumerStatefulWidget {
  const NotificationScheduleAllowedPeople({
    super.key,
    required this.allowedUserIds,
  });

  final List<String> allowedUserIds;

  @override
  ConsumerState<NotificationScheduleAllowedPeople> createState() =>
      _NotificationScheduleAllowedPeopleState();
}

class _NotificationScheduleAllowedPeopleState
    extends ConsumerState<NotificationScheduleAllowedPeople>
    with GuardedActionState<NotificationScheduleAllowedPeople> {
  Future<void> _add() async {
    final container = ProviderScope.containerOf(context, listen: false);
    final member = await pickMember(context);
    if (member == null) return;
    await writeNotificationSchedule(
      container,
      guard,
      whatFailed: 'add that person to your off-hours list',
      write: (actions) => actions.addNotificationScheduleAllowedUser(member.id),
    );
  }

  Future<void> _remove(String userId) => writeNotificationSchedule(
    ProviderScope.containerOf(context, listen: false),
    guard,
    whatFailed: 'remove that person from your off-hours list',
    write: (actions) => actions.removeNotificationScheduleAllowedUser(userId),
  );

  @override
  Widget build(BuildContext context) {
    final members = ref.watch(membersProvider).valueOrNull ?? const [];
    final byId = {for (final m in members) m.id: m};

    return SettingsRowGroup(
      children: [
        const _ListLabel('PEOPLE'),
        for (final (id, name) in [
          for (final id in widget.allowedUserIds)
            (
              id,
              byId[id]?.displayName ??
                  watchPersonName(ref, id, unanswered: 'Former member'),
            ),
        ])
          AppListRow(
            leading: switch (byId[id]) {
              final member? => UserAvatar.known(
                name: name,
                userId: id,
                avatarUpdatedAt: member.avatarUpdatedAt,
                subject: AvatarSubject.of(member),
                profileColour: profileColourOfUser(member),
                size: AppAvatarSize.s28,
              ),
              null => UserAvatar(
                name: name,
                userId: id,
                size: AppAvatarSize.s28,
              ),
            },
            label: name,
            trailing: AppIconButton(
              icon: AppIcons.dismiss,
              semanticLabel: 'Remove $name',
              onPressed: () => _remove(id),
            ),
          ),
        _AddRow(label: 'Add a person', onTap: _add),
        if (actionError != null)
          Padding(
            padding: const EdgeInsets.all(AppSpacing.s16),
            child: AppErrorState(
              message: actionError!,
              onDismiss: clearActionError,
            ),
          ),
      ],
    );
  }
}

/// "Always notify me about" - Channels.
class NotificationScheduleAllowedChannels extends ConsumerStatefulWidget {
  const NotificationScheduleAllowedChannels({
    super.key,
    required this.allowedChannelIds,
  });

  final List<String> allowedChannelIds;

  @override
  ConsumerState<NotificationScheduleAllowedChannels> createState() =>
      _NotificationScheduleAllowedChannelsState();
}

class _NotificationScheduleAllowedChannelsState
    extends ConsumerState<NotificationScheduleAllowedChannels>
    with GuardedActionState<NotificationScheduleAllowedChannels> {
  late final Stream<List<Channel>> _channels = _channelsStream();

  Future<void> _add() async {
    final container = ProviderScope.containerOf(context, listen: false);
    final store = await container.read(storeProvider.future);
    final channels = await store.allChannels();
    if (!mounted) return;
    final picked = await showAppSheet<Channel>(
      context,
      builder: (context) => ChannelPickerSheet(channels: channels),
    );
    if (picked == null) return;
    await writeNotificationSchedule(
      container,
      guard,
      whatFailed: 'add that channel to your off-hours list',
      write: (actions) =>
          actions.addNotificationScheduleAllowedChannel(picked.id),
    );
  }

  Future<void> _remove(String channelId) => writeNotificationSchedule(
    ProviderScope.containerOf(context, listen: false),
    guard,
    whatFailed: 'remove that channel from your off-hours list',
    write: (actions) =>
        actions.removeNotificationScheduleAllowedChannel(channelId),
  );

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Channel>>(
      stream: _channels,
      builder: (context, snapshot) {
        final byId = {
          for (final c in snapshot.data ?? const <Channel>[]) c.id: c,
        };
        return SettingsRowGroup(
          children: [
            const _ListLabel('CHANNELS'),
            for (final id in widget.allowedChannelIds)
              AppListRow(
                leading: Icon(
                  ChannelGlyphKind.of(byId[id]?.kind ?? 'text').icon,
                ),
                label: byId[id]?.name ?? 'Former channel',
                trailing: AppIconButton(
                  icon: AppIcons.dismiss,
                  semanticLabel: 'Remove ${byId[id]?.name ?? 'channel'}',
                  onPressed: () => _remove(id),
                ),
              ),
            _AddRow(label: 'Add a channel', onTap: _add),
            if (actionError != null)
              Padding(
                padding: const EdgeInsets.all(AppSpacing.s16),
                child: AppErrorState(
                  message: actionError!,
                  onDismiss: clearActionError,
                ),
              ),
          ],
        );
      },
    );
  }

  Stream<List<Channel>> _channelsStream() async* {
    final store = await ref.read(storeProvider.future);
    yield* store.watchChannels();
  }
}

/// The mono caps label that opens each list in the always-let-through card.
class _ListLabel extends StatelessWidget {
  const _ListLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        AppSpacing.s12,
        AppSpacing.s16,
        AppSpacing.s8,
      ),
      child: Text(
        text,
        style: AppText.micro.copyWith(
          fontFamily: AppFonts.mono,
          letterSpacing: 1,
          color: tokens.textSecondary,
        ),
      ),
    );
  }
}

class _AddRow extends StatelessWidget {
  const _AddRow({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Semantics(
      container: true,
      button: true,
      label: label,
      child: InkWell(
        onTap: onTap,
        child: ExcludeSemantics(
          child: Container(
            constraints: const BoxConstraints(minHeight: 52),
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s16),
            child: Text(
              '+ $label',
              style: AppText.caption.copyWith(
                color: tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// "Always let through": who and what may notify outside the schedule's hours.
class NotificationAlwaysLetThroughSection extends ConsumerWidget {
  const NotificationAlwaysLetThroughSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final schedule = ref.watch(notificationScheduleProvider).valueOrNull;
    if (schedule == null) return const SizedBox.shrink();
    return SettingsSectionCard(
      title: 'Always let through',
      description: 'These reach you outside your hours too.',
      children: [
        NotificationScheduleAllowedPeople(
          allowedUserIds: schedule.allowedUserIds,
        ),
        NotificationScheduleAllowedChannels(
          allowedChannelIds: schedule.allowedChannelIds,
        ),
      ],
    );
  }
}
