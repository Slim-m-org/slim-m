// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One member's access to one channel: the deny "Remove access" writes, and its way back.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../permissions.dart';
import '../../../providers/providers.dart';

typedef ChannelMember = ({String channelId, String memberId});

int _removedBits(bool isVoice) =>
    Perm.viewChannel | (isVoice ? Perm.connect : 0);

Future<api.ChannelOverwrite?> _memberOverwrite(
  api.SlimmApi client,
  ChannelMember key,
) async => (await client.getChannelOverwrites(key.channelId))
    .where((o) => o.kind == api.OverwriteTarget.member && o.id == key.memberId)
    .firstOrNull;

/// Whether the member's own overwrite hides the channel from them; only for a viewer with MANAGE_ROLES there.
final memberAccessRemovedProvider = FutureProvider.autoDispose
    .family<bool, ChannelMember>((ref, key) async {
      final overwrite = await _memberOverwrite(ref.watch(apiProvider), key);
      return (overwrite?.deny ?? 0) & Perm.viewChannel != 0;
    });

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

/// Denies the member the channel, keeping whatever else their overwrite says.
Future<void> denyMemberChannel(
  api.SlimmApi client,
  ChannelMember key, {
  required bool isVoice,
}) async {
  final existing = await _memberOverwrite(client, key);
  final denied = _removedBits(isVoice);
  await _write(
    client,
    key,
    allow: (existing?.allow ?? 0) & ~denied,
    deny: (existing?.deny ?? 0) | denied,
  );
}

/// What "Give access back" came to; nothing is written for the two before [restored] that need somebody else.
enum ChannelAccessRestore {
  restored,

  /// The viewer does not hold what the member would have to be given.
  viewerCannotGrant,

  /// Without the role list nobody can tell whether lifting the deny is enough.
  rolesUnknown,

  /// Written, and the server still does not list them in the channel.
  stillHidden,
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

// Asks the server, which also knows ceilings no overwrite lifts, such as a connector bot's approval.
Future<bool> _listedInChannel(api.SlimmApi client, ChannelMember key) async {
  String? after;
  while (true) {
    final page = await client.listMembers(after: after, channel: key.channelId);
    if (page.any((m) => m.id == key.memberId)) return true;
    if (page.isEmpty || page.last.id == after) return false;
    after = page.last.id;
  }
}

/// Takes back the deny [denyMemberChannel] wrote, and allows whatever of those rights the member would still lack.
Future<ChannelAccessRestore> restoreMemberChannel(
  api.SlimmApi client,
  api.UserProfile member,
  String channelId, {
  required bool isVoice,
  required List<api.Role>? roles,
  required int viewerPermissions,
}) async {
  if (roles == null) return ChannelAccessRestore.rolesUnknown;
  final key = (channelId: channelId, memberId: member.id);
  final overwrites = await client.getChannelOverwrites(channelId);
  final existing = overwrites
      .where((o) => o.kind == api.OverwriteTarget.member && o.id == member.id)
      .firstOrNull;
  final removed = _removedBits(isVoice);
  final deny = (existing?.deny ?? 0) & ~removed;
  var allow = existing?.allow ?? 0;
  final missing =
      removed &
      ~_effective(member, roles, overwrites, (allow: allow, deny: deny));
  final handedBack = missing | ((existing?.deny ?? 0) & removed);
  if (handedBack & ~viewerPermissions != 0) {
    return ChannelAccessRestore.viewerCannotGrant;
  }
  allow |= missing;
  if (allow != 0 || deny != 0) {
    await _write(client, key, allow: allow, deny: deny);
  } else if (existing != null) {
    await client.deleteChannelOverwrite(
      channelId: channelId,
      kind: api.OverwriteTarget.member,
      id: member.id,
    );
  }
  return await _listedInChannel(client, key)
      ? ChannelAccessRestore.restored
      : ChannelAccessRestore.stillHidden;
}
