// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What this device holds of the list of Spaces, in its key store beside the sessions (decision 0174).
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_platform/platform.dart' show KeyStore;

import '../../../providers/web_session.dart' show WebSessionMode;
import 'space_list_lock.dart';
import 'space_list_records.dart';

@immutable
class SavedSpaceList {
  const SavedSpaceList({
    this.userId,
    this.on = false,
    this.keys = const [],
    this.records = const SpaceRecords(),
    this.said = const {},
    this.hidden = const {},
    this.signedOut = const {},
    this.unwritten = false,
    this.declined = const {},
  });

  /// Null for what cannot be used at all.
  static SavedSpaceList? tryFromJson(Object? json) {
    if (json is! Map) return null;
    final userId = json['user'];
    return SavedSpaceList(
      userId: userId is String ? userId : null,
      on: json['on'] == true,
      keys: [
        if (json['keys'] case final List<Object?> keys)
          for (final key in keys) ?SpaceListKey.tryFromJson(key),
      ],
      records: SpaceRecords.fromJson(json['spaces']),
      said: _spacesFrom(json['said']),
      hidden: _wordsFrom(json['hidden']),
      signedOut: _spacesFrom(json['signed_out']),
      unwritten: json['unwritten'] == true,
      declined: _wordsFrom(json['declined']),
    );
  }

  /// The account in the official Space the list belongs to. Kept after switching off, as
  /// signing out there still takes its Spaces along.
  final String? userId;

  /// Whether the list is kept now. With no [keys] it is there and not open here.
  final bool on;

  /// The one to lock with first, then an older one the stored list may still have.
  final List<SpaceListKey> keys;
  final SpaceRecords records;

  /// What this device last wrote about its own accounts, so it writes again only once that changed.
  final Map<String, ListedSpace> said;

  /// Spaces taken off this device only.
  final Set<String> hidden;

  /// Signed out here because another device removed them, until somebody says they have seen it.
  final Map<String, ListedSpace> signedOut;

  /// Whether somebody changed something here that the stored list does not have yet.
  final bool unwritten;

  /// Accounts whose "Not now" stands on this device, as hashes; outlives everything else here.
  final Set<String> declined;

  /// Only what outlives the person.
  SavedSpaceList get forgotten => SavedSpaceList(declined: declined);

  SavedSpaceList copyWith({
    bool? on,
    List<SpaceListKey>? keys,
    SpaceRecords? records,
    Map<String, ListedSpace>? said,
    Set<String>? hidden,
    Map<String, ListedSpace>? signedOut,
    bool? unwritten,
    Set<String>? declined,
  }) => SavedSpaceList(
    userId: userId,
    on: on ?? this.on,
    keys: keys ?? this.keys,
    records: records ?? this.records,
    said: said ?? this.said,
    hidden: hidden ?? this.hidden,
    signedOut: signedOut ?? this.signedOut,
    unwritten: unwritten ?? this.unwritten,
    declined: declined ?? this.declined,
  );

  Map<String, Object?> toJson() => {
    'user': ?userId,
    if (userId != null) ...{
      'on': on,
      'keys': [for (final key in keys) key.toJson()],
      'spaces': records.toJson(),
      'said': _spacesToJson(said),
      'hidden': [...hidden],
      'signed_out': _spacesToJson(signedOut),
      'unwritten': unwritten,
    },
    'declined': [...declined],
  };
}

Set<String> _wordsFrom(Object? json) => {
  if (json case final List<Object?> words) ...words.whereType<String>(),
};

Map<String, ListedSpace> _spacesFrom(Object? json) => {
  if (json is Map)
    for (final MapEntry(:key, :value) in json.entries)
      if (key is String && value is Map)
        key: ?ListedSpace.tryFromJson(key, value),
};

Map<String, Object?> _spacesToJson(Map<String, ListedSpace> spaces) => {
  for (final MapEntry(:key, :value) in spaces.entries) key: value.toJson(),
};

const spaceListHandle = 'slimm.space_list';

/// Keeps it as the session of the official Space is kept (decision 0141): a browser never stores
/// the key, and where it stores no sign-in it stores no list either.
class SpaceListStore {
  SpaceListStore(this._keys, {this.mode = WebSessionMode.native});

  final KeyStore _keys;
  final WebSessionMode mode;

  /// Whether a reload asks for the password again.
  bool get forgetsKey => mode != WebSessionMode.native;

  /// What a browser does not store, for as long as the page is open.
  SavedSpaceList _held = const SavedSpaceList();

  Future<SavedSpaceList> load() async {
    final stored = await _stored();
    return switch (mode) {
      WebSessionMode.native => stored,
      WebSessionMode.cookie =>
        stored.on && stored.userId == _held.userId
            ? stored.copyWith(keys: _held.keys)
            : stored.copyWith(keys: const []),
      WebSessionMode.memory => _held.copyWith(declined: stored.declined),
    };
  }

  Future<SavedSpaceList> _stored() async {
    try {
      final raw = await _keys.read(spaceListHandle);
      if (raw == null) return const SavedSpaceList();
      return SavedSpaceList.tryFromJson(jsonDecode(raw)) ??
          const SavedSpaceList();
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.auth,
        'Could not read the saved list of Spaces',
        error,
        stack,
      );
      return const SavedSpaceList();
    }
  }

  Future<void> save(SavedSpaceList list) async {
    _held = list;
    final kept = switch (mode) {
      WebSessionMode.native => list,
      WebSessionMode.cookie => list.copyWith(keys: const []),
      WebSessionMode.memory => list.forgotten,
    };
    try {
      if (kept.userId == null && kept.declined.isEmpty) {
        return await _keys.delete(spaceListHandle);
      }
      await _keys.put(spaceListHandle, jsonEncode(kept.toJson()));
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.auth,
        'Could not save the list of Spaces on this device',
        error,
        stack,
      );
    }
  }
}
