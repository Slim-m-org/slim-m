// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One member's access to one channel: the deny "Remove access" writes, and its way back.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../permissions.dart';
import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';

typedef ChannelMember = ({String channelId, String memberId});

/// The channels this member's own overwrite hides from them, among those the viewer could give back.
final memberHiddenChannelsProvider = FutureProvider.autoDispose
    .family<List<String>, String>((ref, memberId) async {
      Timer? burst;
      final changes = ref.watch(liveEventsProvider).listen((event) {
        if (event is! api.OverwriteChanged) return;
        // One editor save sends a frame per channel; ask once when they stop.
        burst?.cancel();
        burst = Timer(const Duration(milliseconds: 300), ref.invalidateSelf);
      });
      ref.onDispose(() {
        burst?.cancel();
        changes.cancel();
      });
      try {
        return await ref.watch(apiProvider).getMemberHiddenChannels(memberId);
      } on api.NotFoundException {
        // A server from before the route names none, so the card still offers the removal.
        return const [];
      }
    });

api.ChannelOverwrite? _ownOf(
  List<api.ChannelOverwrite> overwrites,
  String memberId,
) => overwrites
    .where((o) => o.kind == api.OverwriteTarget.member && o.id == memberId)
    .firstOrNull;

Future<void> _write(
  api.SlimmApi client,
  ChannelMember key, {
  required int allow,
  required int deny,
}) => client.batchSetChannelOverwrites(
  channelId: key.channelId,
  overwrites: [
    api.ChannelOverwriteEdit(
      kind: api.OverwriteTarget.member,
      id: key.memberId,
      allow: allow,
      deny: deny,
    ),
  ],
);

/// Denies the member View, which the server also needs for a call, and touches no other bit.
Future<void> denyMemberChannel(api.SlimmApi client, ChannelMember key) async {
  final own = _ownOf(
    await client.getChannelOverwrites(key.channelId),
    key.memberId,
  );
  await _write(
    client,
    key,
    allow: (own?.allow ?? 0) & ~Perm.viewChannel,
    deny: (own?.deny ?? 0) | Perm.viewChannel,
  );
}

/// Takes away the View denial and nothing else; an overwrite left empty is cleared.
Future<void> restoreMemberChannel(
  api.SlimmApi client,
  ChannelMember key,
) async {
  final own = _ownOf(
    await client.getChannelOverwrites(key.channelId),
    key.memberId,
  );
  if (own == null) return;
  // A Connect denial beside it may have been set by hand, so it stays and is asked about.
  final deny = own.deny & ~Perm.viewChannel;
  if (own.allow == 0 && deny == 0) {
    await client.deleteChannelOverwrite(
      channelId: key.channelId,
      kind: api.OverwriteTarget.member,
      id: key.memberId,
    );
    return;
  }
  await _write(client, key, allow: own.allow, deny: deny);
}

/// The server's evaluation order: roles, then the `@everyone` overwrite, the role overwrites together, the member's own.
int _effective(
  api.UserProfile member,
  List<api.Role> roles,
  List<api.ChannelOverwrite> overwrites,
  ({int allow, int deny}) own,
) {
  final held = [
    for (final role in roles)
      if (!role.isEveryone && member.roleIds.contains(role.id)) role.id,
  ];
  var bits = 0;
  for (final role in roles) {
    if (role.isEveryone || held.contains(role.id)) bits |= role.permissions;
  }
  if (bits & Perm.administrator != 0) return Perm.all;
  final everyoneId = roles.where((r) => r.isEveryone).firstOrNull?.id;
  var allow = 0;
  var deny = 0;
  for (final o in overwrites) {
    if (o.kind != api.OverwriteTarget.role) continue;
    if (o.id == everyoneId) bits = (bits & ~o.deny) | o.allow;
  }
  for (final o in overwrites) {
    if (o.kind != api.OverwriteTarget.role || !held.contains(o.id)) continue;
    allow |= o.allow;
    deny |= o.deny;
  }
  bits = (bits | allow) & ~deny;
  return (bits & ~own.deny) | own.allow;
}

/// Whether the server lists the member as able to view the channel.
Future<bool> memberViewsChannel(api.SlimmApi client, ChannelMember key) async {
  String? after;
  while (true) {
    final page = await client.listMembers(after: after, channel: key.channelId);
    if (page.any((m) => m.id == key.memberId)) return true;
    if (page.isEmpty || page.last.id == after) return false;
    after = page.last.id;
  }
}

/// Whether the member's own overwrite or their roles keep them out of the call; [roles] null answers by the overwrite alone.
Future<bool> memberLacksConnect(
  api.SlimmApi client,
  api.UserProfile member,
  String channelId,
  List<api.Role>? roles,
) async {
  final overwrites = await client.getChannelOverwrites(channelId);
  final own = _ownOf(overwrites, member.id);
  final bits = (allow: own?.allow ?? 0, deny: own?.deny ?? 0);
  if (bits.deny & Perm.connect != 0) return true;
  return roles != null &&
      _effective(member, roles, overwrites, bits) & Perm.connect == 0;
}

/// Allows the member [bit] by name. False, writing nothing, when View has been denied again since the question was put.
Future<bool> allowMember(
  api.SlimmApi client,
  ChannelMember key,
  int bit,
) async {
  final own = _ownOf(
    await client.getChannelOverwrites(key.channelId),
    key.memberId,
  );
  final deny = own?.deny ?? 0;
  if (deny & Perm.viewChannel != 0) return false;
  await _write(client, key, allow: (own?.allow ?? 0) | bit, deny: deny & ~bit);
  return true;
}
