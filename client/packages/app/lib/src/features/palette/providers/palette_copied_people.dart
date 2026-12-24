// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// People copied from Discord, looked up while a name is typed into the
/// palette: they are no members, and there can be thousands of them.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import '../../messages/providers/message_search.dart';

const _limit = 50;

class PaletteCopiedPeople extends ChangeNotifier {
  PaletteCopiedPeople(this._read, {required this.pause});

  final ProviderReader _read;
  final Duration pause;

  final _found = <String, api.UserProfile>{};

  /// What was asked for and answered in full, so nobody else has it in their name.
  final _complete = <String>{};

  /// Set once the server cannot say; it is then not asked again.
  bool _unavailable = false;
  String? _wanted;
  Timer? _timer;
  bool _disposed = false;

  List<api.UserProfile> get people => _found.values.toList();

  /// Whether somebody not in [people] may be called [folded].
  bool isUndecided(String folded) =>
      !_unavailable && !_complete.any(folded.contains);

  /// Asks for [typed] once typing has paused, unless the answer is known.
  void look(String typed) {
    final name = api.foldMarks(typed).replaceFirst('@', '').trim();
    if (name == _wanted) return;
    _timer?.cancel();
    _wanted = name;
    if (!isUndecided(name)) return;
    _timer = Timer(pause, () => unawaited(_ask(name)));
  }

  Future<void> _ask(String name) async {
    try {
      final people = await _read(
        apiProvider,
      ).listImportedPeople(query: name, limit: _limit);
      if (people.length < _limit) _complete.add(name);
      for (final person in people) {
        _found[person.id] = person;
      }
    } on Object catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.ui,
        'Could not look up copied people for a search',
        error,
        stack,
      );
      _unavailable = true;
    }
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
