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
    show
        myPermissionsProvider,
        ownProfileKnownProvider,
        roleLadderProvider,
        fullRolesProvider,
        rolesProvider;
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/run_guarded.dart';
import '../../channels/providers/channel_by_id_provider.dart';
import '../../channels/providers/channel_permissions.dart';
import '../../voice/providers/call_presence.dart';
import '../providers/member_actions.dart';
import '../providers/member_channel_access.dart';
import '../providers/member_moderation_error.dart';
import '../providers/member_presence.dart' show channelMembersProvider;
import 'member_eject.dart';
import 'member_moderation_gates.dart';

/// Whether [profile] can be shut out of [channel], or let back in, at all.
bool _isAccessSubject(
  WidgetRef ref,
  Channel? channel,
  api.UserProfile profile,
) {
  // A temporary room's overwrites follow its lobby, so the server refuses any written to it.
  if (channel == null || channel.roomOwnerId != null) return false;
  if (channel.kind == 'dm' || channel.isThread) return false;
  if (!ref.watch(roleLadderProvider).outranks(profile)) return false;
  // Waits for the role list to settle, so a row never shows for an administrator and then leaves.
  final roles = ref.watch(rolesProvider);
  final settled = roles.hasValue || roles.hasError;
  return settled && !memberIsAdministrator(profile, roles.valueOrNull);
}

bool _mayRemove(WidgetRef ref, Channel? channel, api.UserProfile profile) =>
    channel != null &&
    ref
        .watch(myChannelPermissionsProvider(channel.id))
        .hasPermission(Perm.manageRoles) &&
    _isAccessSubject(ref, channel, profile);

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

/// Whether a failed read is worth showing: only to somebody who could give something back.
/// Asked after the failure alone, since it may read `GET /channels`.
bool _managesSomewhere(WidgetRef ref, String? channelId) {
  bool manages(int bits) => bits.hasPermission(Perm.manageRoles);
  return manages(ref.watch(myPermissionsProvider)) ||
      (channelId != null &&
          manages(ref.watch(myChannelPermissionsProvider(channelId)))) ||
      (ref
              .watch(myVisibleChannelsProvider)
              .valueOrNull
              ?.any((c) => manages(c.permissions ?? 0)) ??
          false);
}

/// Whether to ask which channels [profile] is shut out of. The route answers anybody, and cheaply,
/// so rank is all that is checked, once the own profile is there to check it with.
bool _asksForHidden(WidgetRef ref, api.UserProfile profile) =>
    ref.watch(ownProfileKnownProvider) &&
    ref.watch(roleLadderProvider).outranks(profile);

/// Whether there is anything here, so "Moderate..." can show for it: a removal from the card's channel, or a way back.
bool offersChannelAccess(
  WidgetRef ref,
  String? channelId,
  api.UserProfile profile,
) {
  if (!_asksForHidden(ref, profile)) return false;
  final read = ref.watch(memberHiddenChannelsProvider(profile.id));
  // A failed read still opens the view, which says so and offers another go.
  if (read.hasError && !read.hasValue) return _managesSomewhere(ref, channelId);
  final restorable = (read.valueOrNull ?? const <String>[]).any(
    (id) => _isAccessSubject(
      ref,
      ref.watch(channelByIdProvider(id)).valueOrNull,
      profile,
    ),
  );
  final removable =
      channelId != null &&
      _mayRemove(
        ref,
        ref.watch(channelByIdProvider(channelId)).valueOrNull,
        profile,
      );
  return restorable || removable;
}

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
    if (!_asksForHidden(ref, profile)) return const SizedBox.shrink();
    final hidden = ref.watch(memberHiddenChannelsProvider(profile.id));
    if (hidden.hasError && !hidden.hasValue) {
      return _managesSomewhere(ref, channelId)
          ? _section([_unread(ref)])
          : const SizedBox.shrink();
    }
    // No row until it answers, rather than the wrong one.
    if (!hidden.hasValue) return const SizedBox.shrink();
    final rows = <Widget>[];
    final openedId = channelId;
    if (openedId != null && !hidden.requireValue.contains(openedId)) {
      final opened = ref.watch(channelByIdProvider(openedId)).valueOrNull;
      if (_mayRemove(ref, opened, profile)) {
        rows.add(_removeRow(context, opened!));
      }
    }
    for (final id in hidden.requireValue) {
      final channel = ref.watch(channelByIdProvider(id)).valueOrNull;
      if (_isAccessSubject(ref, channel, profile)) {
        rows.addAll(_removedRows(context, channel!));
      }
    }
    return rows.isEmpty ? const SizedBox.shrink() : _section(rows);
  }

  Widget _section(List<Widget> rows) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const AppMenuDivider(),
      const AppMenuLabel('Channel access'),
      ...rows,
    ],
  );

  Widget _unread(WidgetRef ref) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s12),
    child: AppErrorState(
      message:
          'Could not read which channels ${profile.displayName} is shut out of.',
      onRetry: () => ref.invalidate(memberHiddenChannelsProvider(profile.id)),
    ),
  );

  List<Widget> _removedRows(BuildContext context, Channel channel) => [
    AppMenuFootnote(ActionLabels.noAccess(channel.name)),
    AppMenuItem(
      label: ActionLabels.giveAccessBack,
      semanticLabel: '${ActionLabels.giveAccessBack} to #${channel.name}',
      leading: AppIcons.restoreAccess,
      onTap: () => unawaited(_restore(context, channel)),
    ),
  ];

  ChannelMember _key(Channel channel) =>
      (channelId: channel.id, memberId: profile.id);

  void _refresh(ProviderContainer container, Channel channel) {
    container.invalidate(memberHiddenChannelsProvider(profile.id));
    container.invalidate(channelMembersProvider(channel.id));
  }

  /// Null when the question could not be answered, so nothing is claimed either way.
  Future<bool?> _views(ProviderContainer container, Channel channel) async {
    try {
      return await container
          .read(memberActionsProvider)
          .viewsChannel(_key(channel));
    } on api.ApiException {
      return null;
    }
  }

  Future<void> _restore(BuildContext context, Channel channel) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final name = profile.displayName;
    final restored = await guard(
      whatFailed:
          'give ${api.notForLog(name)} access to #${api.notForLog(channel.name)} back',
      action: () => container
          .read(memberActionsProvider)
          .restoreChannelAccess(_key(channel)),
    );
    if (!restored) return;
    _refresh(container, channel);
    final views = await _views(container, channel);
    if (views == null || !host.mounted) return;
    if (!views && !await _letIn(context, container, channel)) return;
    if (!channel.hostsCall) return;
    // Their own denial alone after a plain give back; the roles count too once they were let in by name.
    await _offerConnect(container, channel, byName: !views);
  }

  /// Offers the allow by name where their roles do not open the channel; false ends the way back.
  Future<bool> _letIn(
    BuildContext context,
    ProviderContainer container,
    Channel channel,
  ) async {
    final name = profile.displayName;
    final yes = await confirmChoice(
      host,
      title: 'Their roles do not open #${channel.name}',
      message: 'Let $name in personally?',
      confirmLabel: 'Let them in',
      cancelLabel: 'Not now',
    );
    if (!yes) return false;
    if (!await _allow(container, channel, Perm.viewChannel)) return false;
    final now = await _views(container, channel);
    if (now ?? true) return now ?? false;
    // The app-level host shows it, so the card gets out of its way.
    if (context.mounted) onDone();
    container.read(memberModerationErrorProvider.notifier).state =
        '$name still cannot see #${channel.name}. '
        'Check what their roles or their bot approval allow.';
    return false;
  }

  Future<void> _offerConnect(
    ProviderContainer container,
    Channel channel, {
    required bool byName,
  }) async {
    final name = profile.displayName;
    final lacks = await _lacksConnect(
      container,
      channel,
      byName ? container.read(fullRolesProvider) : null,
    );
    if (!lacks || !host.mounted) return;
    final join = await confirmChoice(
      host,
      title: '$name still may not join #${channel.name}',
      message: 'Let them join?',
      confirmLabel: 'Let them join',
      cancelLabel: 'Not now',
      cancelIsDefault: true,
    );
    if (join) await _allow(container, channel, Perm.connect);
  }

  Future<bool> _lacksConnect(
    ProviderContainer container,
    Channel channel,
    List<api.Role>? roles,
  ) async {
    try {
      return await container
          .read(memberActionsProvider)
          .lacksConnect(profile, channel.id, roles);
    } on api.ApiException {
      return false;
    }
  }

  /// Writes one allow by name, saying why where it could not.
  Future<bool> _allow(
    ProviderContainer container,
    Channel channel,
    int bit,
  ) async {
    final name = profile.displayName;
    var written = false;
    final ran = await guard(
      whatFailed:
          'let ${api.notForLog(name)} into #${api.notForLog(channel.name)}',
      action: () async {
        written = await container
            .read(memberActionsProvider)
            .allow(_key(channel), bit);
      },
    );
    if (!ran) return false;
    _refresh(container, channel);
    if (!written) {
      container.read(memberModerationErrorProvider.notifier).state =
          'Somebody removed $name\'s access to #${channel.name} again, '
          'so nothing was changed.';
    }
    return written;
  }

  Widget _removeRow(BuildContext context, Channel channel) => AppMenuItem(
    label: ActionLabels.removeAccess(channel.name),
    leading: AppIcons.revoke,
    tone: AppMenuItemTone.danger,
    onTap: () => unawaited(_remove(context, channel)),
  );

  Future<bool> _followsCategory(
    ProviderContainer container,
    Channel channel,
  ) async {
    try {
      return await container
          .read(memberActionsProvider)
          .channelFollowsCategory(channel.id);
    } on api.ApiException {
      return false;
    }
  }

  /// Asks, saying what goes; in their call, ejecting is offered beside it.
  Future<ConfirmAnswer> _confirmRemoval(
    Channel channel, {
    required bool follows,
  }) {
    final name = profile.displayName;
    final lost = channel.hostsCall ? 'see or join' : 'see';
    final unfollows = follows
        ? ' #${channel.name} stops following its category.'
        : '';
    return confirmDangerousActionOr(
      host,
      title: "Remove $name's access to #${channel.name}?",
      confirmLabel: 'Remove access',
      live: (ref) {
        final inCall =
            channel.hostsCall &&
            (watchInCall(ref, profile.id, channel.id) ?? false);
        final mayEject = inCall && mayEjectFrom(ref, profile, channel.id);
        final endsCall = inCall ? ' It also ends their call.' : '';
        return (
          message:
              'They can no longer $lost #${channel.name} until somebody gives '
              'access back. They stay in the Space.$endsCall$unfollows',
          otherLabel: mayEject ? 'Eject from call instead' : null,
          canConfirm: true,
        );
      },
    );
  }

  Future<void> _remove(BuildContext context, Channel channel) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final name = profile.displayName;
    final follows = await _followsCategory(container, channel);
    if (!host.mounted) return;
    final answer = await _confirmRemoval(channel, follows: follows);
    switch (answer) {
      case ConfirmAnswer.cancel:
        return;
      case ConfirmAnswer.other:
        if (context.mounted) onDone();
        await ejectFromCall(container, profile, channel.id);
        return;
      case ConfirmAnswer.confirm:
        break;
    }
    final ok = await guard(
      whatFailed:
          "remove ${api.notForLog(name)}'s access to #${api.notForLog(channel.name)}",
      action: () => container
          .read(memberActionsProvider)
          .removeChannelAccess(_key(channel)),
    );
    if (!ok) return;
    _refresh(container, channel);
    if (context.mounted) onDone();
  }
}
