// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whose name a `from:` or `mentions:` being typed can still become. A display
/// name has spaces, and a filter word ends at the first one unless a known
/// name goes on behind it.
library;

import 'package:slimm_api/api.dart' as api;

String _folded(String name) =>
    api.foldMarks(name).replaceAll(RegExp(r'\s+'), ' ');

class PersonNames {
  PersonNames(this.people, {this.isUndecided});

  static final none = PersonNames(const []);

  final List<api.UserProfile> people;

  /// True for a name somebody not in [people] may have, while a server is asked.
  final bool Function(String folded)? isUndecided;

  /// Whether typing on from [typed] can still end in somebody's name.
  bool goesOn(String typed) {
    final name = _bare(typed);
    return people.any((p) => _folded(p.displayName).startsWith(name)) ||
        (isUndecided?.call(name) ?? false);
  }

  /// Who is called exactly [typed]; null for a username, which needs no help.
  api.UserProfile? called(String typed) {
    final name = _bare(typed).trimRight();
    if (people.any((p) => p.username.toLowerCase() == name)) return null;
    return people.where((p) => _folded(p.displayName) == name).firstOrNull;
  }

  static String _bare(String typed) {
    final name = _folded(typed.trimLeft());
    return name.startsWith('@') ? name.substring(1) : name;
  }
}
