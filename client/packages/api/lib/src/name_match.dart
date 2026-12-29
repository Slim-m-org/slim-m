// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether what was typed finds a person, a role or a channel: the one rule
/// every search box uses.
library;

import 'models.dart';
import 'text_marks.dart';

/// Whether any of [names] holds [query] by its plain letters; an empty query
/// matches everything.
bool nameMatches(String query, Iterable<String?> names) {
  final needle = foldMarks(query.trim());
  if (needle.isEmpty) return true;
  return names.any((name) => name != null && foldMarks(name).contains(needle));
}

/// [nameMatches] over the two names a person goes by.
bool personMatches(String query, UserProfile person) =>
    nameMatches(query, [person.displayName, person.username]);
