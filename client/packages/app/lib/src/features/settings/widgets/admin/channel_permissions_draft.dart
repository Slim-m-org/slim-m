// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The grid's unsaved edits: what was loaded, what the admin changed since,
/// and the writes that would save it.
library;

import 'package:slimm_api/api.dart' as api;

import 'channel_permissions_cell.dart';
import 'channel_permissions_columns.dart';
import 'channel_permissions_rebase.dart';

class OverwriteDraft {
  /// `column.key` -> (allow, deny), for every column currently shown -
  /// loaded overwrites plus anything a pending edit or a freshly added
  /// column has touched.
  Map<String, (int, int)> pending = {};
  Map<String, (int, int)> original = {};

  /// Columns that existed in [original] but the caller removed; cleared via
  /// `deleteChannelOverwrite` on save.
  final Set<String> removed = {};

  bool get loaded => _loaded;
  bool _loaded = false;

  static Map<String, (int, int)> _rows(List<api.ChannelOverwrite> overwrites) =>
      {for (final o in overwrites) '${o.kind.wire}:${o.id}': (o.allow, o.deny)};

  /// Takes the first answer; later calls do nothing.
  void seed(List<api.ChannelOverwrite> overwrites) {
    if (_loaded) return;
    _loaded = true;
    original = _rows(overwrites);
    pending = {...original};
  }

  /// Starts over from what the server holds now.
  void reseed(List<api.ChannelOverwrite> overwrites) {
    _loaded = false;
    removed.clear();
    seed(overwrites);
  }

  /// Applies what another admin or the Private switch changed, keeping every
  /// cell, column or removal the local admin has already edited.
  void mergeRemote(List<api.ChannelOverwrite> overwrites) {
    final fresh = _rows(overwrites);
    mergeRemoteRows(
      original: original,
      pending: pending,
      removed: removed,
      fresh: fresh,
    );
    original = fresh;
  }

  bool get isDirty => removed.isNotEmpty || _changed.isNotEmpty;

  int get changeCount => removed.length + _changed.length;

  /// Every column a save would write or clear.
  Set<String> get touched => {...removed, for (final e in _changed) e.key};

  Iterable<MapEntry<String, (int, int)>> get _changed =>
      pending.entries.where((e) => original[e.key] != e.value);

  List<api.ChannelOverwriteEdit> get edits => [
    for (final entry in _changed)
      api.ChannelOverwriteEdit(
        kind: parseOverwriteKey(entry.key).$1,
        id: parseOverwriteKey(entry.key).$2,
        allow: entry.value.$1,
        deny: entry.value.$2,
      ),
  ];

  /// The removed columns as a category's batch takes them: with no bits set.
  List<api.ChannelOverwriteEdit> get clearingEdits => [
    for (final key in removed)
      api.ChannelOverwriteEdit(
        kind: parseOverwriteKey(key).$1,
        id: parseOverwriteKey(key).$2,
      ),
  ];

  /// Moves one cell on: inherit, allow, deny; allow is skipped unless [grantable].
  void cycle(String key, int bit, {required bool grantable}) {
    final (allow, deny) = pending[key] ?? (0, 0);
    final next = switch (CellState.resolve(allow, deny, bit)) {
      CellState.inherit => grantable ? CellState.allow : CellState.deny,
      CellState.allow => CellState.deny,
      CellState.deny => CellState.inherit,
    };
    var newAllow = allow & ~bit;
    var newDeny = deny & ~bit;
    switch (next) {
      case CellState.allow:
        newAllow |= bit;
      case CellState.deny:
        newDeny |= bit;
      case CellState.inherit:
        break;
    }
    pending[key] = (newAllow, newDeny);
  }

  void add(String key) {
    pending.putIfAbsent(key, () => (0, 0));
    removed.remove(key);
  }

  void remove(String key) {
    pending.remove(key);
    if (original.containsKey(key)) removed.add(key);
  }

  /// A removal the server has taken, so a retry does not send it again.
  void removalSaved(String key) {
    removed.remove(key);
    original.remove(key);
  }

  void discard() {
    pending = {...original};
    removed.clear();
  }
}
