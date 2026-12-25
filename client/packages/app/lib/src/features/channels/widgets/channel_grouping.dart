// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Pure ordering over a channel listing, shared by the rail's sections and
/// the next/previous-channel shortcuts so the two cannot drift apart the way
/// `orderedChannels` and `DirectMessagesSection` once did: cycling used to
/// land on a different channel than the one the rail showed first.
///
/// Grouping is by category, not by kind, per docs/decisions/
/// 0006-channel-categories.md: `kind` decides a channel's behaviour (a
/// transcript or a call), `categoryId` decides which rail section it renders
/// in, and a channel of any kind may sit in any category.
library;

import 'package:slimm_data/data.dart';

import '../providers/dms.dart';
import 'category_tree.dart';

/// Every DM in [channels] but the caller's own Notes, in listing order: Notes
/// is the footer's button, not a row (decision 0111).
List<Channel> railDirectMessages(List<Channel> channels) => [
  for (final channel in channels)
    if (channel.kind == dmChannelKind && !channel.isPersonalSpace) channel,
];

/// [channels] (already restricted to live, non-DM, non-thread ones) bucketed
/// by category id, each bucket sorted by `position` with every temporary room
/// moved right under its own lobby and every private thread under its channel - `null` for the implicit uncategorised
/// section, which always sorts first regardless of where it falls among
/// [categories].
Map<String?, List<Channel>> channelsByCategory(List<Channel> channels) {
  final sorted = [...channels]
    ..sort((a, b) => a.position.compareTo(b.position));
  final byCategory = <String?, List<Channel>>{};
  for (final channel in sorted) {
    (byCategory[channel.categoryId] ??= []).add(channel);
  }
  return byCategory.map((id, bucket) => MapEntry(id, _nestedInOrder(bucket)));
}

/// Which rows of one listing sit under another: a copied server can bring
/// thousands of private threads, so each row's host is looked up, not searched.
class RowHosts {
  RowHosts(Iterable<Channel> listed)
    : _makesRooms = {for (final c in listed) c.id: c.createsRooms == true};

  final Map<String, bool> _makesRooms;

  /// Whether [channel] is a private thread of a listed channel. Like any other
  /// thread it is found in that channel, not in the rail.
  bool isThread(Channel channel) =>
      _makesRooms.containsKey(channel.privateUnder);

  /// The listed row [channel] belongs under: a private thread's channel, or a
  /// temporary room's lobby (decision 0065).
  String? of(Channel channel) {
    if (isThread(channel)) return channel.privateUnder;
    return _makesRooms[channel.roomLobbyId] == true
        ? channel.roomLobbyId
        : null;
  }
}

/// Server positions put a room below its lobby, but a drag or a second lobby
/// can interleave them; the rail follows the row's own link instead.
List<Channel> _nestedInOrder(List<Channel> bucket) {
  final hosts = RowHosts(bucket);
  final under = <String, List<Channel>>{};
  for (final c in bucket) {
    if (hosts.of(c) case final host?) (under[host] ??= []).add(c);
  }
  if (under.isEmpty) return bucket;
  return [
    for (final c in bucket)
      if (hosts.of(c) == null) ...[c, ...?under[c.id]],
  ];
}

/// [channels] grouped and ordered the way the rail renders them: the rail's
/// [directMessages] (every one, in listing order, when not given), then every non-DM channel bucketed by category -
/// uncategorised first, then each of [categories] in tree order (a parent's
/// own channels before its sub-categories') - mixed kind within a bucket,
/// ordered by the channel's own position. Notes is not a row, so cycling
/// never lands on it, nor on a private thread the rail hides ([showsThread]).
List<Channel> orderedChannels(
  List<Channel> channels,
  List<ChannelCategoryRow> categories, {
  List<Channel>? directMessages,
  bool Function(Channel thread)? showsThread,
}) {
  final hosts = RowHosts(channels);
  final byCategory = channelsByCategory(
    channels
        .where(
          (c) =>
              c.kind != dmChannelKind &&
              c.parentMessageId == null &&
              (!hosts.isThread(c) || (showsThread?.call(c) ?? false)),
        )
        .toList(),
  );
  return [
    ...directMessages ?? railDirectMessages(channels),
    ...byCategory[null] ?? const [],
    for (final category in CategoryTree(categories).ordered)
      ...byCategory[category.id] ?? const [],
  ];
}
