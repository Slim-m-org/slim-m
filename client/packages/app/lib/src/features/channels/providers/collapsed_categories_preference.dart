// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which channel categories the account has folded in the rail (design
/// review note 8/2), kept on this device. A category id is globally unique,
/// so one flat set per account covers every Space it opens.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../../../providers/providers.dart';
import '../../../providers/session_scope.dart';

const collapsedCategoriesKey = 'slimm.rail.collapsed_categories';

/// Filed per account so the next one on this device never gets the last one's folds.
String collapsedCategoriesStorageKey(String? userId) =>
    userId == null ? collapsedCategoriesKey : '$collapsedCategoriesKey.$userId';

Set<String> loadCollapsedCategories(
  SharedPreferences prefs, [
  String key = collapsedCategoriesKey,
]) => prefs.getStringList(key)?.toSet() ?? {};

class CollapsedCategoriesController extends StateNotifier<Set<String>> {
  CollapsedCategoriesController(this._ref)
    : _key = collapsedCategoriesStorageKey(
        _ref.read(sessionProvider).tokens?.userId,
      ),
      super(const {}) {
    _last = _load();
  }

  final Ref _ref;
  final String _key;

  /// The load, then each change in turn, so none starts from a set another is still writing.
  late Future<void> _last;

  Future<void> _load() async {
    final prefs = await _ref.read(preferencesProvider.future);
    await _takeOverShared(prefs);
    if (mounted) state = loadCollapsedCategories(prefs, _key);
  }

  /// Folds were once one list for every Space, so each account starts from a copy and the list stays.
  Future<void> _takeOverShared(SharedPreferences prefs) async {
    final shared = prefs.getStringList(collapsedCategoriesKey);
    if (shared == null || prefs.containsKey(_key)) return;
    await prefs.setStringList(_key, shared);
  }

  Future<void> toggle(String categoryId) => _change((folded) {
    if (!folded.remove(categoryId)) folded.add(categoryId);
  });

  /// Folds or unfolds a category as its chevron reads: one under a folded
  /// parent reads folded, so unfolding it opens the parent too, in one write.
  Future<void> toggleShown(String categoryId, {String? parentId}) =>
      _change((folded) {
        if (parentId != null && folded.contains(parentId)) {
          folded.removeAll([parentId, categoryId]);
        } else if (!folded.remove(categoryId)) {
          folded.add(categoryId);
        }
      });

  Future<void> _change(void Function(Set<String> folded) edit) {
    final done = _last.then((_) => _write(edit));
    // The caller hears of the failure from [done]; the next write still has to run.
    _last = done.catchError((Object error, StackTrace stack) {
      AppLog.swallowed(LogTag.data, 'Could not keep a fold', error, stack);
    });
    return done;
  }

  /// Changes the stored set, not this copy: another tab may have written to it since this one read it.
  Future<void> _write(void Function(Set<String> folded) edit) async {
    final prefs = await _ref.read(preferencesProvider.future);
    if (!mounted) return;
    // Read and written with no wait between, so two quick changes cannot both start from one list.
    final next = loadCollapsedCategories(prefs, _key);
    edit(next);
    state = next;
    await prefs.setStringList(_key, next.toList());
  }
}

final collapsedCategoriesProvider =
    StateNotifierProvider<CollapsedCategoriesController, Set<String>>((ref) {
      followSession(ref);
      return CollapsedCategoriesController(ref);
    });
