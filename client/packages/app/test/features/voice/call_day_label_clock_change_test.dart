// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A call on the day the clocks go forward reads as yesterday the day after,
/// though only 23 hours lie between the two midnights.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/format.dart';

/// The first day of 2026 this machine's time zone makes shorter than 24 hours.
DateTime? _shortDay() {
  for (var day = 1; day <= 365; day++) {
    final start = DateTime(2026, 1, day);
    final next = DateTime(2026, 1, day + 1);
    if (next.difference(start) < const Duration(hours: 24)) return start;
  }
  return null;
}

void main() {
  final short = _shortDay();

  // Runs wherever CI does: days are counted from dates, never from elapsed hours.
  test('two dates 23 hours apart are a day apart', () {
    final from = DateTime.utc(2026, 3, 29);
    final to = from.add(const Duration(hours: 23, minutes: 59));
    expect(calendarDaysBetween(from, to), 0);
    expect(
      calendarDaysBetween(
        DateTime.utc(2026, 3, 29, 1),
        DateTime.utc(2026, 3, 30),
      ),
      1,
    );
  });

  test('the day after the clocks go forward, the call was yesterday', () {
    final call = DateTime(short!.year, short.month, short.day, 20);
    final now = DateTime(short.year, short.month, short.day + 1, 12);
    expect(
      callDayLabel(
        call.millisecondsSinceEpoch,
        now: now.millisecondsSinceEpoch,
      ),
      'yesterday',
    );
  }, skip: short == null ? 'this time zone never changes its clocks' : false);
}
