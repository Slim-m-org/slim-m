// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What this device's copy of the list becomes after each thing that can happen to it.
/// Nothing here saves or sends; see space_list_keeper.dart for that.
library;

import '../../accounts/providers/account.dart' show originOf;
import 'space_list_host.dart';
import 'space_list_lock.dart';
import 'space_list_records.dart';
import 'space_list_state.dart';

class SpaceListLedger {
  const SpaceListLedger(this.host, this.now);

  final SpaceListHost host;
  final DateTime Function() now;

  /// How far ahead of this device's clock another device may be before its word is not taken.
  static const clockSlack = Duration(days: 1);

  int get _now => now().millisecondsSinceEpoch;

  /// A time far ahead would beat every later change, so what claims one is left out.
  SpaceRecords believable(SpaceRecords found) =>
      found.writtenBy(_now + clockSlack.inMilliseconds);

  /// What a "Not now" is filed under: says neither who nor where.
  String declinedKey(String userId) =>
      spaceKeyOf('${originOf(host.official)}|$userId');

  /// [before] once this device follows the list of [userId], with [found] taken in.
  SavedSpaceList following(
    SavedSpaceList before, {
    required String userId,
    required SpaceListKey key,
    required SpaceRecords found,
  }) {
    var next = SavedSpaceList(
      userId: userId,
      on: true,
      keys: [key],
      records: before.records.mergedWith(believable(found)),
      said: before.said,
      hidden: before.hidden,
      signedOut: before.signedOut,
      declined: {...before.declined}..remove(declinedKey(userId)),
    );
    if (!before.on) {
      // Removed elsewhere before this device had the list says nothing about a sign-in here.
      for (final space in host.spaces()) {
        if (!space.signedIn || space.trial) continue;
        next = _listAgain(next, space.listed);
      }
    }
    return observed(next);
  }

  SavedSpaceList _listAgain(SavedSpaceList list, ListedSpace space) {
    final records = list.records.backOn(space, now: _now);
    return identical(records, list.records)
        ? list
        : list.copyWith(
            records: records,
            said: {...list.said, spaceKeyOf(space.origin): space},
          );
  }

  /// [list] once somebody signed in to [space], so what was said about it here before is over.
  SavedSpaceList cameBack(SavedSpaceList list, ListedSpace space) {
    final key = spaceKeyOf(space.origin);
    return _listAgain(list, space).copyWith(
      hidden: {...list.hidden}..remove(key),
      signedOut: {...list.signedOut}..remove(key),
    );
  }

  /// [list] with what changed since this device last said something of its own accounts.
  ///
  /// What another device says of the same Space stays, or the two would write over each other for ever.
  SavedSpaceList observed(SavedSpaceList list) {
    var records = list.records;
    final said = {...list.said};
    for (final space in host.spaces()) {
      if (!space.known || host.isOfficial(space.origin)) continue;
      final record = records.of(space.origin);
      if (record != null && record.state != SpaceRecordState.listed) continue;
      final key = spaceKeyOf(space.origin);
      final own = space.listed;
      final before = said[key];
      said[key] = own;
      final isNews = record == null || (before != null && before != own);
      if (!isNews || record?.space == own) continue;
      records = records.stamped(
        space.origin,
        (at) => SpaceRecord.listed(own, at),
        now: _now,
      );
    }
    return list.copyWith(records: records, said: said);
  }

  SavedSpaceList removed(
    SavedSpaceList list,
    String origin, {
    required bool everywhere,
  }) {
    final key = spaceKeyOf(origin);
    final next = list.copyWith(signedOut: {...list.signedOut}..remove(key));
    if (!list.on) return next.copyWith(records: list.records.without(origin));
    if (!everywhere) {
      // Already gone from every device: there is nothing to hide, and it may come back on the list.
      final gone = list.records.byKey[key]?.state == SpaceRecordState.gone;
      return gone ? next : next.copyWith(hidden: {...list.hidden, key});
    }
    return next.copyWith(
      records: list.records.stamped(origin, SpaceRecord.gone, now: _now),
      said: {...list.said}..remove(key),
      unwritten: true,
    );
  }

  SavedSpaceList leftOut(
    SavedSpaceList list,
    ListedSpace space, {
    required bool leftOut,
  }) {
    final key = spaceKeyOf(space.origin);
    return list.copyWith(
      records: list.records.stamped(
        space.origin,
        leftOut ? SpaceRecord.leftOut : (at) => SpaceRecord.listed(space, at),
        now: _now,
      ),
      said: leftOut
          ? ({...list.said}..remove(key))
          : {...list.said, key: space},
      unwritten: true,
    );
  }

  /// [list] once this device was signed out of [space] because another one removed it.
  SavedSpaceList signedOutOf(SavedSpaceList list, DeviceSpace space) {
    final key = spaceKeyOf(space.origin);
    return list.copyWith(
      signedOut: {...list.signedOut, key: list.said[key] ?? space.listed},
      said: {...list.said}..remove(key),
    );
  }

  SavedSpaceList switchedOff(SavedSpaceList list) => list.copyWith(
    on: false,
    keys: const [],
    records: list.records.onlyListed,
    said: const {},
    unwritten: false,
  );
}

/// A list the official Space handed out to [userId], who just signed in and was not asked yet.
///
/// Held in memory only: before the yes nothing of it is saved and nothing is written.
class FoundSpaceList {
  const FoundSpaceList(this.userId, this.key, this.records);

  final String userId;
  final SpaceListKey key;
  final SpaceRecords records;
}
