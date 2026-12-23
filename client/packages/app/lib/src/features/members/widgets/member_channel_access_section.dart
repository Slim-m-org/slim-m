// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Moderate view's channel access rows: remove it from the channel the card
/// was opened from, and give it back there or in any voice channel.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart' show Channel, ChannelKinds;
import 'package:slimm_design_system/design_system.dart';

import '../../../action_labels.dart';
import '../../../permissions.dart';
import '../../../providers/admin_providers.dart'
    show roleLadderProvider, rolesProvider;
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/run_guarded.dart';
import '../../channels/providers/channel_by_id_provider.dart';
import '../../channels/providers/channel_permissions.dart';
import '../../voice/providers/member_voice_channel.dart';
import '../providers/member_actions.dart';
import '../providers/member_channel_access.dart';
import '../providers/member_moderation_error.dart';
import '../providers/member_presence.dart' show channelMembersProvider;
import 'member_eject.dart';

/// Whether [profile]'s access to [channel] is this viewer's to change.
bool _mayChangeAccess(
  WidgetRef ref,
  Channel? channel,
  api.UserProfile profile,
) {
  // A temporary room's overwrites follow its lobby, so the server refuses any written to it.
  if (channel == null || channel.roomOwnerId != null) return false;
  if (channel.kind == 'dm' || channel.isThread) return false;
  final mine = ref.watch(myChannelPermissionsProvider(channel.id));
  if (!mine.hasPermission(Perm.manageRoles)) return false;
  if (!ref.watch(roleLadderProvider).outranks(profile)) return false;
  // GET /roles needs MANAGE_ROLES, so it is asked only past that gate, and the row waits for it so it never shows for an administrator and leaves.
  final roles = ref.watch(rolesProvider);
  final settled = roles.hasValue || roles.hasError;
  return settled && !memberIsAdministrator(profile, roles.valueOrNull);
}

/// Whether no overwrite can deny [profile]: the Space owner, or a member whose
/// roles carry administrator.
bool memberIsAdministrator(api.UserProfile profile, List<api.Role>? roles) =>
    profile.isOwner ||
    (roles?.any(
          (r) =>
              profile.roleIds.contains(r.id) &&
              r.permissions.hasPermission(Perm.administrator),
        ) ??
        false);

/// Whether the card's channel has anything here, so "Moderate..." can show for it.
bool offersChannelAccess(
  WidgetRef ref,
  String channelId,
  api.UserProfile profile,
) => _mayChangeAccess(
  ref,
  ref.watch(channelByIdProvider(channelId)).valueOrNull,
  profile,
);

class MemberChannelAccessSection extends ConsumerWidget {
  const MemberChannelAccessSection({
    super.key,
    required this.profile,
    required this.host,
    required this.guard,
    required this.onDone,
    this.channelId,
  });

  final api.UserProfile profile;
  final String? channelId;
  final BuildContext host;
  final Guard guard;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final openedId = channelId;
    final opened = openedId == null
        ? null
        : ref.watch(channelByIdProvider(openedId)).valueOrNull;
    final voice =
        ref.watch(visibleVoiceChannelsProvider).valueOrNull ??
        const <Channel>[];
    final channels = <String, Channel>{
      if (opened != null) opened.id: opened,
      for (final channel in voice) channel.id: channel,
    };
    final rows = <Widget>[];
    for (final channel in channels.values) {
      if (!_mayChangeAccess(ref, channel, profile)) continue;
      final removed = ref.watch(
        memberAccessRemovedProvider((
          channelId: channel.id,
          memberId: profile.id,
        )),
      );
      // Nothing until the read settles, so a row never shows and then turns into its opposite.
      if (!removed.hasValue && !removed.hasError) continue;
      if (removed.valueOrNull ?? false) {
        rows.addAll(_removedRows(context, channel));
      } else if (channel.id == openedId) {
        rows.add(_removeRow(context, ref, channel));
      }
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AppMenuDivider(),
        const AppMenuLabel('Channel access'),
        ...rows,
      ],
    );
  }

  List<Widget> _removedRows(BuildContext context, Channel channel) => [
    AppMenuFootnote(ActionLabels.noAccess(channel.name)),
    AppMenuItem(
      label: ActionLabels.giveAccessBack,
      semanticLabel: '${ActionLabels.giveAccessBack} to #${channel.name}',
      leading: AppIcons.restoreAccess,
      onTap: () => unawaited(_restore(context, channel)),
    ),
  ];

  Future<void> _restore(BuildContext context, Channel channel) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final key = (channelId: channel.id, memberId: profile.id);
    var result = ChannelAccessRestore.restored;
    final ok = await guard(
      whatFailed: 'give ${profile.displayName} access to #${channel.name} back',
      action: () async {
        result = await container
            .read(memberActionsProvider)
            .restoreChannelAccess(
              profile,
              channel.id,
              isVoice: channel.hostsCall,
              roles: container.read(rolesProvider).valueOrNull,
              viewerPermissions: container.read(
                myChannelPermissionsProvider(channel.id),
              ),
            );
      },
    );
    if (!ok) return;
    container.invalidate(memberAccessRemovedProvider(key));
    container.invalidate(channelMembersProvider(channel.id));
    final problem = _restoreProblem(result, channel);
    if (problem == null) return;
    // The app-level host shows it, so the card gets out of its way.
    onDone();
    container.read(memberModerationErrorProvider.notifier).state = problem;
  }

  String? _restoreProblem(ChannelAccessRestore result, Channel channel) {
    final name = profile.displayName;
    final still = '$name still has no access to #${channel.name}.';
    final reach = channel.hostsCall ? 'see and join' : 'see';
    return switch (result) {
      ChannelAccessRestore.restored => null,
      ChannelAccessRestore.viewerCannotGrant =>
        '$still Only somebody who can $reach it can give it back.',
      ChannelAccessRestore.rolesUnknown =>
        '$still Only somebody who manages roles can give it back.',
      ChannelAccessRestore.stillHidden =>
        '$still Check what their roles or their bot approval allow.',
    };
  }

  Widget _removeRow(BuildContext context, WidgetRef ref, Channel channel) {
    final target = watchEjectTarget(ref, profile);
    final inThisCall = target?.channelId == channel.id;
    return AppMenuItem(
      label: ActionLabels.removeAccess(channel.name),
      leading: AppIcons.revoke,
      tone: AppMenuItemTone.danger,
      onTap: () => unawaited(_remove(context, channel, inThisCall)),
    );
  }

  Future<void> _remove(
    BuildContext context,
    Channel channel,
    bool inThisCall,
  ) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final name = profile.displayName;
    final answer = await confirmDangerousActionOr(
      host,
      title: "Remove $name's access to #${channel.name}?",
      message:
          'They can no longer ${channel.hostsCall ? 'see or join' : 'see'} '
          '#${channel.name} until somebody gives access back. '
          'They stay in the Space.',
      confirmLabel: 'Remove access',
      otherLabel: inThisCall ? 'Eject from call instead' : null,
    );
    switch (answer) {
      case ConfirmAnswer.cancel:
        return;
      case ConfirmAnswer.other:
        onDone();
        await ejectFromCall(container, profile, channel.id);
        return;
      case ConfirmAnswer.confirm:
        break;
    }
    final ok = await guard(
      whatFailed: "remove $name's access to #${channel.name}",
      action: () => container.read(memberActionsProvider).removeChannelAccess((
        channelId: channel.id,
        memberId: profile.id,
      ), isVoice: channel.hostsCall),
    );
    if (!ok) return;
    container.invalidate(channelMembersProvider(channel.id));
    onDone();
  }
}
