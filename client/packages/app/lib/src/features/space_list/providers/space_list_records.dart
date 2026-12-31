// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the list of Spaces says, and how two devices' copies become one (decision 0174).
library;

import 'dart:convert';

import 'package:cryptography/dart.dart' show DartSha256;
import 'package:flutter/foundation.dart';

import '../../accounts/providers/account.dart' show originOf;

/// In rising order of what wins when two records carry the same time.
enum SpaceRecordState { listed, leftOut, gone }

/// What the server takes at most for a Space's name and for a username.
const maxListedName = 64;
const maxListedUsername = 32;

/// Controls, line breaks and marks that turn the direction of text, which could draw a line of their own.
final _notOnOneLine = RegExp(
  r'[\u0000-\u001f\u007f-\u009f\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069]+',
);

String _oneLine(String said, int most) {
  final line = said.replaceAll(_notOnOneLine, ' ').trim();
  return String.fromCharCodes(line.runes.take(most)).trim();
}

/// A Space somebody can sign in to.
@immutable
class ListedSpace {
  const ListedSpace._(this.address, this.name, this.username);

  /// With [name] and [username] cut to one short line, as a server can call itself anything.
  factory ListedSpace({
    required Uri address,
    required String name,
    required String username,
  }) {
    final line = _oneLine(name, maxListedName);
    return ListedSpace._(
      address,
      line.isEmpty ? address.host : line,
      _oneLine(username, maxListedUsername),
    );
  }

  /// Null unless [json] names an address that belongs under [key].
  static ListedSpace? tryFromJson(String key, Map<Object?, Object?> json) {
    final address = Uri.tryParse('${json['address']}');
    final username = json['username'];
    if (address == null || username is! String) return null;
    if (!address.isScheme('http') && !address.isScheme('https')) return null;
    if (address.host.isEmpty || address.userInfo.isNotEmpty) return null;
    if (spaceKeyOf(originOf(address)) != key) return null;
    final name = json['name'];
    return ListedSpace(
      address: address,
      name: name is String ? name : '',
      username: username,
    );
  }

  final Uri address;
  final String name;
  final String username;

  String get origin => originOf(address);

  /// Shown beside the name wherever the Space is offered, as anybody can call a Space anything.
  String get shownAddress => address.authority;

  Map<String, Object?> toJson() => {
    'address': address.toString(),
    'name': name,
    'username': username,
  };

  @override
  bool operator ==(Object other) =>
      other is ListedSpace &&
      other.address == address &&
      other.name == name &&
      other.username == username;

  @override
  int get hashCode => Object.hash(address, name, username);
}

/// The latest thing known about one Space. Only a listed one says which Space it is.
@immutable
class SpaceRecord {
  const SpaceRecord.listed(ListedSpace this.space, this.at)
    : state = SpaceRecordState.listed;
  const SpaceRecord.leftOut(this.at)
    : state = SpaceRecordState.leftOut,
      space = null;
  const SpaceRecord.gone(this.at) : state = SpaceRecordState.gone, space = null;

  /// Null for one that cannot be used, so one bad record never drops the rest.
  static SpaceRecord? tryFromJson(String key, Object? json) {
    if (json is! Map) return null;
    final at = json['at'];
    if (at is! int) return null;
    switch (json['state']) {
      case 'gone':
        return SpaceRecord.gone(at);
      case 'out':
        return SpaceRecord.leftOut(at);
      case 'in':
        final space = ListedSpace.tryFromJson(key, json);
        return space == null ? null : SpaceRecord.listed(space, at);
      default:
        return null;
    }
  }

  final SpaceRecordState state;

  /// When it was written, in unix milliseconds, and always later than what it replaced.
  final int at;
  final ListedSpace? space;

  Map<String, Object?> toJson() => {
    'state': switch (state) {
      SpaceRecordState.listed => 'in',
      SpaceRecordState.leftOut => 'out',
      SpaceRecordState.gone => 'gone',
    },
    'at': at,
    ...?space?.toJson(),
  };

  /// The same answer whichever of the two is asked, so devices never disagree.
  bool _beats(SpaceRecord other) {
    if (at != other.at) return at > other.at;
    if (state != other.state) return state.index > other.state.index;
    return jsonEncode(toJson()).compareTo(jsonEncode(other.toJson())) > 0;
  }

  @override
  bool operator ==(Object other) =>
      other is SpaceRecord &&
      other.state == state &&
      other.at == at &&
      other.space == space;

  @override
  int get hashCode => Object.hash(state, at, space);
}

/// What a Space is filed under: a removed one keeps this and not its address.
String spaceKeyOf(String origin) => base64Url
    .encode(
      const DartSha256().hashSync(utf8.encode(origin)).bytes.sublist(0, 16),
    )
    .replaceAll('=', '');

/// Removals kept at most; the oldest are forgotten first.
const maxKeptRemovals = 100;

@immutable
class SpaceRecords {
  const SpaceRecords([this.byKey = const {}]);

  factory SpaceRecords.fromJson(Object? json) => SpaceRecords({
    if (json is Map)
      for (final MapEntry(:key, :value) in json.entries)
        if (key is String) key: ?SpaceRecord.tryFromJson(key, value),
  });

  final Map<String, SpaceRecord> byKey;

  Map<String, Object?> toJson() => {
    for (final MapEntry(:key, :value) in byKey.entries) key: value.toJson(),
  };

  SpaceRecord? of(String origin) => byKey[spaceKeyOf(origin)];

  /// A removed [space] listed again; any other record stays as it is.
  SpaceRecords backOn(ListedSpace space, {required int now}) =>
      of(space.origin)?.state == SpaceRecordState.gone
      ? stamped(space.origin, (at) => SpaceRecord.listed(space, at), now: now)
      : this;

  /// With [origin]'s record replaced by what [make] gives for a time later than the old one.
  SpaceRecords stamped(
    String origin,
    SpaceRecord Function(int at) make, {
    required int now,
  }) {
    final before = of(origin)?.at;
    final at = before != null && before >= now ? before + 1 : now;
    return SpaceRecords({...byKey, spaceKeyOf(origin): make(at)})._trimmed();
  }

  SpaceRecords mergedWith(SpaceRecords other) => SpaceRecords({
    ...byKey,
    for (final MapEntry(:key, :value) in other.byKey.entries)
      key: switch (byKey[key]) {
        final mine? when !value._beats(mine) => mine,
        _ => value,
      },
  })._trimmed();

  /// Without what claims to be written after [latest], which no later change could ever beat.
  SpaceRecords writtenBy(int latest) => SpaceRecords({
    for (final MapEntry(:key, :value) in byKey.entries)
      if (value.at <= latest) key: value,
  });

  /// Whether both say the same of every Space but those filed under [aside].
  bool sameExcept(Set<String> aside, SpaceRecords other) => mapEquals(
    {...byKey}..removeWhere((key, _) => aside.contains(key)),
    {...other.byKey}..removeWhere((key, _) => aside.contains(key)),
  );

  SpaceRecords without(String origin) =>
      SpaceRecords({...byKey}..remove(spaceKeyOf(origin)));

  /// Only the Spaces somebody can sign in to, for a list no longer shared with other devices.
  SpaceRecords get onlyListed => SpaceRecords({
    for (final MapEntry(:key, :value) in byKey.entries)
      if (value.state == SpaceRecordState.listed) key: value,
  });

  SpaceRecords _trimmed() {
    final gone = [
      for (final entry in byKey.entries)
        if (entry.value.state == SpaceRecordState.gone) entry,
    ];
    if (gone.length <= maxKeptRemovals) return this;
    // By key too, so two devices forget the same ones.
    gone.sort((a, b) {
      final byTime = b.value.at.compareTo(a.value.at);
      return byTime != 0 ? byTime : a.key.compareTo(b.key);
    });
    return SpaceRecords(
      {...byKey}..removeWhere(
        (key, _) => gone.skip(maxKeptRemovals).any((e) => e.key == key),
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SpaceRecords && mapEquals(other.byKey, byKey);

  @override
  int get hashCode => Object.hashAllUnordered(byKey.values);
}
