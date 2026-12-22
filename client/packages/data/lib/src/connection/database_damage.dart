// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tells a damaged database file, which no retry can fix, from every other
/// reason a database might not answer.
library;

import '../database.dart';

/// SQLite's own check found the file inconsistent.
class DatabaseDamaged implements Exception {
  const DatabaseDamaged(this.finding);

  final String finding;

  @override
  String toString() => 'DatabaseDamaged: $finding';
}

const _sqliteCorrupt = 11;
const _sqliteNotADatabase = 26;

final _sqliteCode = RegExp(r'SqliteException\((\d+)\)');

/// Whether SQLite itself called the file damaged; a lost download, a lock or a
/// storage fault is not that.
bool isDatabaseDamage(Object error) {
  if (error is DatabaseDamaged) return true;
  // Read from the text, because a failure inside a migration crosses the worker twice and arrives as a string.
  final code = int.tryParse(_sqliteCode.firstMatch('$error')?.group(1) ?? '');
  if (code == null) return false;
  return const {_sqliteCorrupt, _sqliteNotADatabase}.contains(code & 0xff);
}

/// Reads the whole file once and throws when its pages do not fit together, so
/// damage shows here instead of at whichever query first meets it.
///
/// The check also reports values that break a constraint. Those pages are
/// sound, so only its findings about the file itself count.
Future<void> checkForDamage(SlimmDatabase db) async {
  final rows = await db.customSelect('PRAGMA quick_check(1)').get();
  for (final row in rows) {
    final finding = '${row.data.values.first}';
    if (finding.startsWith('*** in database')) throw DatabaseDamaged(finding);
  }
}
