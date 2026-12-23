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

/// Takes back the deny [denyMemberChannel] wrote and nothing else; an overwrite left empty is cleared.
Future<void> restoreMemberChannel(
  api.SlimmApi client,
  ChannelMember key, {
  required bool isVoice,
}) async {
  final existing = await _memberOverwrite(client, key);
  if (existing == null) return;
  final deny = existing.deny & ~_removedBits(isVoice);
  if (existing.allow == 0 && deny == 0) {
    await client.deleteChannelOverwrite(
      channelId: key.channelId,
      kind: api.OverwriteTarget.member,
      id: key.memberId,
    );
    return;
  }
  await _write(client, key, allow: existing.allow, deny: deny);
}
