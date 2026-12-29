// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How well a member answers what was typed after an `@`.
library;

import 'package:slimm_api/api.dart' as api;

/// Lower is better; null is no match. Exact, then prefix, then the start of a
/// later word in a multi-word name, then anywhere.
int? mentionRank(String term, api.UserProfile member) =>
    nameRank(term, [member.displayName, member.username]);

/// [mentionRank] over any set of names, so a role scores on the same scale
/// as a person.
int? nameRank(String term, List<String> names) {
  final needle = api.foldMarks(term);
  if (needle.isEmpty) return 0;
  final folded = [for (final n in names) api.foldMarks(n)];
  if (folded.any((n) => n == needle)) return 0;
  if (folded.any((n) => n.startsWith(needle))) return 1;
  if (folded.any((n) => _wordStarts(n).any((w) => w.startsWith(needle)))) {
    return 2;
  }
  if (folded.any((n) => n.contains(needle))) return 3;
  return null;
}

Iterable<String> _wordStarts(String text) {
  final words = text.split(RegExp(r'[\s._-]+'));
  return words.skip(1);
}
